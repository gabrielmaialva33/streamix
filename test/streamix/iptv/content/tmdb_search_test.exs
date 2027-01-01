defmodule Streamix.Iptv.Content.TmdbSearchTest do
  # Req's default options and the TMDB settings are global.
  use ExUnit.Case, async: false

  alias Streamix.Iptv.Content.TmdbSearch
  alias Streamix.Iptv.{Movie, Series}

  setup do
    previous = Application.get_env(:streamix, :tmdb)
    previous_options = Req.default_options()
    Application.put_env(:streamix, :tmdb, enabled: true, api_token: "test-token")
    Req.default_options(plug: {Req.Test, __MODULE__}, retry: false)

    on_exit(fn ->
      if previous,
        do: Application.put_env(:streamix, :tmdb, previous),
        else: Application.delete_env(:streamix, :tmdb)

      Req.default_options(previous_options)
    end)

    # Answers are cached beyond a test run: a fresh title keeps the request real.
    %{title: "Titulo#{System.unique_integer([:positive])}x#{:rand.uniform(1_000_000_000)}"}
  end

  test "asks with the clean title and the year, and skips works of another year", %{title: title} do
    Req.Test.expect(__MODULE__, fn conn ->
      assert conn.request_path == "/3/search/tv"
      params = Plug.Conn.fetch_query_params(conn).query_params
      assert params["query"] == title
      assert params["first_air_date_year"] == "2018"

      Req.Test.json(conn, %{
        "results" => [
          %{"id" => 1, "first_air_date" => "2022-02-17"},
          %{"id" => 2, "first_air_date" => "2018-06-20"}
        ]
      })
    end)

    assert TmdbSearch.find(%Series{name: "#{title} [L] 2018", year: 2018}) == "2"
  end

  test "a movie whose only answers are from another year has no match", %{title: title} do
    Req.Test.expect(__MODULE__, fn conn ->
      assert conn.request_path == "/3/search/movie"
      Req.Test.json(conn, %{"results" => [%{"id" => 1, "release_date" => "2027-01-01"}]})
    end)

    assert TmdbSearch.find(%Movie{name: "#{title} - 2021", year: 2027}) == nil
  end

  test "a row without a name asks nothing" do
    assert TmdbSearch.find(%Movie{name: nil, title: ""}) == nil
  end
end
