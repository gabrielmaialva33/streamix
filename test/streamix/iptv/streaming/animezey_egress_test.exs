defmodule Streamix.Iptv.Streaming.AnimezeyEgressTest do
  @moduledoc """
  An Animezey download ticket only works from the IP that requested it, so
  every media request to its host must leave through the Animezey pool, which
  is the one `ANIMEZEY_PROXY` configures. Other hosts keep the stream pool.
  """

  use Streamix.DataCase, async: false

  import Plug.Test
  import Streamix.IptvFixtures

  alias Streamix.Animezey
  alias Streamix.Iptv.Movie
  alias Streamix.Iptv.Streaming.{ProviderRuntime, RedirectResolver, UpstreamPolicy, VodProxy}
  alias Streamix.Iptv.Streaming.VodMultiplexer
  alias Streamix.Iptv.Streaming.VodMultiplexer.BlockStore

  @media_pool Streamix.AnimezeyMediaFinch
  @stream_pool Streamix.StreamFinch
  @body :binary.copy("a", 2_048)

  setup do
    cache_dir =
      Path.join(System.tmp_dir!(), "streamix-egress-test-#{System.unique_integer([:positive])}")

    server =
      start_supervised!(
        {Bandit,
         plug: __MODULE__.MediaPlug, scheme: :http, port: 0, ip: :loopback, startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(server)

    put_env(:animezey_provider, enabled: true, url: "http://127.0.0.1:#{port}")
    put_env(:vod_block_size_bytes, 1_024)
    put_env(:vod_cache_dir, cache_dir)

    reset()
    attach_finch_telemetry(port)

    on_exit(fn ->
      reset()
      File.rm_rf(cache_dir)
    end)

    %{animezey: "http://127.0.0.1:#{port}", other: "http://localhost:#{port}"}
  end

  test "resolver, HEAD and GET leave through the Animezey pool", %{animezey: base} do
    assert VodProxy.head(conn(:head, "/"), base <> "/d/head", []).status == 200
    assert requests() == [{"GET", @media_pool}, {"HEAD", @media_pool}]

    response = VodProxy.pipe(conn(:get, "/"), base <> "/d/get", [])
    assert response.resp_body == @body
    assert requests() == [{"GET", @media_pool}, {"GET", @media_pool}]
  end

  test "multiplexed blocks leave through the Animezey pool", %{animezey: base} do
    response =
      :get
      |> conn("/")
      |> Plug.Conn.put_req_header("range", "bytes=0-1023")
      |> VodMultiplexer.pipe(base <> "/d/blocks", [], fn _conn -> flunk("fell back") end)

    assert response.status == 206
    assert byte_size(response.resp_body) == 1_024
    assert [_ | _] = pools = Enum.map(requests(), &elem(&1, 1))
    assert Enum.uniq(pools) == [@media_pool]
  end

  test "the per-account connection limit does not stop an Animezey viewer", context do
    put_env(:account_connection_limit, 1)
    put_env(:vod_connection_ceiling, 4)

    # Readahead already holds the only slot an account would have.
    for {base, provider_id, expected} <- [{context.animezey, 91, 206}, {context.other, 92, 555}] do
      {:ok, _readahead} = ProviderRuntime.acquire(provider_id, :vod)

      response =
        :get
        |> conn("/")
        |> Plug.Conn.put_req_header("range", "bytes=0-1023")
        |> VodMultiplexer.pipe(
          base <> "/d/limit",
          [provider_id: provider_id, content_id: provider_id],
          &Plug.Conn.send_resp(&1, 555, "refused")
        )

      assert response.status == expected
    end

    # The direct proxy, which takes over when a block is refused, agrees.
    opts = [provider_id: 91, content_id: 91, media_type: "movie"]
    assert VodProxy.pipe(conn(:get, "/"), context.animezey <> "/d/direct", opts).status == 200
  end

  test "other hosts keep the stream pool", %{other: base} do
    response = VodProxy.pipe(conn(:get, "/"), base <> "/movie", [])

    assert response.resp_body == @body
    assert {"GET", @stream_pool} in requests()
  end

  test "a redirect off the Animezey host leaves its egress", %{animezey: base} do
    response = VodProxy.pipe(conn(:get, "/"), base <> "/redirect", [])

    assert response.resp_body == @body
    assert [{"GET", @media_pool} | rest] = requests()
    assert {"GET", @stream_pool} = List.last(rest)
    refute {"GET", @media_pool} in rest
  end

  test "the track probe reads the file through the Animezey pool", %{animezey: base} do
    provider = global_provider_fixture(%{provider_type: :animezey, url: base, gindex_url: base})
    movie = movie_fixture(provider, %{gindex_path: "z1_probe"})

    Repo.update_all(from(m in Movie, where: m.id == ^movie.id),
      set: [
        gindex_url_cached: base <> "/missing",
        gindex_url_expires_at: DateTime.utc_now(:second) |> DateTime.add(3_600)
      ]
    )

    :ok = Animezey.clear_url_cache()

    assert {:error, :probing} = Animezey.fetch_media_tracks(:movie, movie.id)
    assert_receive {:finch_request, "GET", @media_pool}, 2_000
  end

  test "only the exact host counts as Animezey", %{animezey: base} do
    put_env(:animezey_provider, enabled: true, url: "https://animezey.download")

    assert UpstreamPolicy.media_pool("https://ANIMEZEY.download/d/z1_x") == @media_pool
    assert UpstreamPolicy.media_pool("https://animezey.download.evil/d/z1_x") == @stream_pool
    assert UpstreamPolicy.media_pool(base) == @stream_pool
    assert UpstreamPolicy.media_pool("not a url") == @stream_pool
  end

  defp requests(acc \\ []) do
    receive do
      {:finch_request, method, pool} -> requests([{method, pool} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp attach_finch_telemetry(port) do
    test_pid = self()
    handler_id = {__MODULE__, make_ref()}

    :ok =
      :telemetry.attach(
        handler_id,
        [:finch, :request, :start],
        fn _event, _measurements, %{request: request, name: name}, _config ->
          if request.port == port, do: send(test_pid, {:finch_request, request.method, name})
        end,
        nil
      )

    on_exit(fn -> :telemetry.detach(handler_id) end)
  end

  defp reset do
    RedirectResolver.clear_cache()
    ProviderRuntime.reset()
    BlockStore.reset()
  end

  defp put_env(key, value) do
    previous = Application.fetch_env(:streamix, key)
    Application.put_env(:streamix, key, value)

    on_exit(fn ->
      case previous do
        {:ok, original} -> Application.put_env(:streamix, key, original)
        :error -> Application.delete_env(:streamix, key)
      end
    end)
  end

  defmodule MediaPlug do
    @moduledoc false

    import Plug.Conn

    @body :binary.copy("a", 2_048)

    def init(opts), do: opts

    def call(%{request_path: "/redirect"} = conn, _opts) do
      conn
      |> put_resp_header("location", "http://localhost:#{conn.port}/movie")
      |> send_resp(302, "")
    end

    def call(%{request_path: "/missing"} = conn, _opts), do: send_resp(conn, 404, "")

    def call(conn, _opts) do
      conn = put_resp_header(conn, "content-type", "video/mp4")

      case get_req_header(conn, "range") do
        ["bytes=" <> range] ->
          [first, last] = range |> String.split("-") |> Enum.map(&String.to_integer/1)
          last = min(last, byte_size(@body) - 1)

          conn
          |> put_resp_header("content-range", "bytes #{first}-#{last}/#{byte_size(@body)}")
          |> send_resp(206, binary_part(@body, first, last - first + 1))

        [] ->
          send_resp(conn, 200, @body)
      end
    end
  end
end
