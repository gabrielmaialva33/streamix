defmodule Streamix.Catalog.CanonicalPaginationTest do
  use Streamix.DataCase, async: true
  import Streamix.AccountsFixtures
  import Streamix.IptvFixtures
  alias Streamix.Catalog

  for type <- [:movie, :series] do
    @kind type
    test "#{type} pages use the complete visible set, including late representatives" do
      user = user_fixture()
      provider = provider_fixture(user)
      early = item(@kind, provider, %{name: "Alpha", title: "Alpha", tmdb_id: nil, year: nil})

      middle =
        for n <- 1..121 do
          title = "Beta #{String.pad_leading(to_string(n), 3, "0")}"
          item(@kind, provider, %{name: title, title: title, tmdb_id: nil, year: nil})
        end

      late = item(@kind, provider, %{name: "Zulu", title: "Alpha", tmdb_id: "42", year: nil})

      pages =
        for offset <- 0..120//20,
            row <- listing(@kind, user.id, sort: "name_asc", limit: 20, offset: offset),
            do: row

      assert Enum.map(pages, & &1.id) == Enum.map(middle, & &1.id) ++ [late.id]
      refute Enum.any?(pages, &(&1.id == early.id))
      assert Enum.all?(pages, &Ecto.assoc_loaded?(&1.genres))

      for sort <- ["rating_desc", "created_desc", "year_desc", "name_asc"] do
        whole = listing(@kind, user.id, sort: sort, limit: 200)

        paged =
          for offset <- 0..120//20,
              row <- listing(@kind, user.id, sort: sort, limit: 20, offset: offset),
              do: row

        assert ids(paged) == ids(whole)
      end

      first_queries =
        queries(fn -> listing(@kind, user.id, sort: "name_asc", limit: 20, offset: 0) end)

      last_queries =
        queries(fn -> listing(@kind, user.id, sort: "name_asc", limit: 20, offset: 120) end)

      assert length(first_queries) in 2..3
      assert length(first_queries) == length(last_queries)
      refute Enum.any?(first_queries ++ last_queries, &String.contains?(&1, "OFFSET"))
    end

    test "#{type} snapshots invalidate when visibility or representative metadata changes" do
      user = user_fixture()
      private_owner = user_fixture()
      own = provider_fixture(user)
      foreign = provider_fixture(private_owner, %{visibility: "private"})
      visible = item(@kind, own, %{name: "Alpha", title: "Alpha", tmdb_id: nil, year: nil})
      hidden = item(@kind, foreign, %{name: "Beta", title: "Alpha", tmdb_id: "42", year: nil})
      assert ids(listing(@kind, user.id, sort: "name_asc")) == [visible.id]
      foreign = Repo.update!(Ecto.Changeset.change(foreign, visibility: :public))
      assert ids(listing(@kind, user.id, sort: "name_asc")) == [hidden.id]
      Repo.update!(Ecto.Changeset.change(foreign, visibility: :private))
      assert ids(listing(@kind, user.id, sort: "name_asc")) == [visible.id]
      Repo.update!(Ecto.Changeset.change(visible, title: "Gamma", name: "Gamma"))
      assert [%{name: "Gamma"}] = listing(@kind, user.id, sort: "name_asc")
      assert [] = listing(@kind, user.id, search: "Alpha")
    end
  end

  defp queries(fun) do
    ref = make_ref()

    :ok =
      :telemetry.attach(ref, [:streamix, :repo, :query], &__MODULE__.on_query/4, {self(), ref})

    try do
      fun.()
      receive_queries(ref, [])
    after
      :telemetry.detach(ref)
    end
  end

  def on_query(_event, _measurements, metadata, {owner, ref}) do
    if self() == owner, do: send(owner, {ref, metadata.query})
  end

  defp receive_queries(ref, acc) do
    receive do
      {^ref, sql} -> receive_queries(ref, [sql | acc])
    after
      0 -> acc
    end
  end

  defp item(:movie, provider, attrs), do: movie_fixture(provider, attrs)
  defp item(:series, provider, attrs), do: series_content_fixture(provider, attrs)
  defp listing(:movie, user, opts), do: Catalog.list_visible_movies(user, opts)
  defp listing(:series, user, opts), do: Catalog.list_visible_series(user, opts)
  defp ids(rows), do: Enum.map(rows, & &1.id)
end
