defmodule Streamix.Workers.BackfillTmdbAssetsWorkerTest do
  use Streamix.DataCase, async: false
  use Oban.Testing, repo: Streamix.Repo

  import Streamix.IptvFixtures

  alias Streamix.Workers.BackfillTmdbAssetsWorker

  test "unrated rows wait their turn and rows asked about recently are skipped" do
    provider = global_provider_fixture(%{provider_type: :animezey})
    now = DateTime.utc_now(:second)

    unrated = movie_fixture(provider, %{rating: nil})
    rated = movie_fixture(provider, %{rating: Decimal.new("9.0")})
    old = movie_fixture(provider, %{rating: nil, tmdb_searched_at: DateTime.add(now, -40, :day)})
    _asked = movie_fixture(provider, %{tmdb_searched_at: now})

    assert %{movies: %{ids: 3}} = BackfillTmdbAssetsWorker.enqueue_featured(limit: 10)

    assert [%{args: %{"ids" => [first | _] = ids}}] =
             all_enqueued(worker: BackfillTmdbAssetsWorker)

    assert first == rated.id
    assert Enum.sort(ids) == Enum.sort([unrated.id, rated.id, old.id])

    assert :ok = perform_job(BackfillTmdbAssetsWorker, %{"kind" => "movies", "ids" => ids})
    assert %{movies: %{ids: 0}} = BackfillTmdbAssetsWorker.enqueue_featured(limit: 10)
  end
end
