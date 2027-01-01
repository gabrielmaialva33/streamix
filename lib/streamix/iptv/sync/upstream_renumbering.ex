defmodule Streamix.Iptv.Sync.UpstreamRenumbering do
  @moduledoc """
  Keeps stored rows attached to their titles when a supplier renumbers them.

  The sync finds a row by `(provider_id, upstream id)`. When a supplier
  reimports its library, or the account moves to another panel of the same
  supplier, every title gets another id, and the plain upsert then goes wrong in
  one of two ways:

    * the new ids are unused, so each title gets a second row and the orphan
      cleanup deletes the first, taking everybody's history of it along;
    * the new ids are the old ones in another order, so each row silently turns
      into another title, and history and episodes point at the wrong show.

  So, before the upsert, rows are matched to the listing by title:

    * a row whose title is listed under another id moves to that id and keeps
      its catalog item, history included;
    * further rows of a title that already has one leave a
      `CatalogItemRedirect` to it, and the orphan cleanup removes them;
    * a row whose id now names another title, and whose own title is gone, is
      parked at `- id` and removed by the orphan cleanup too.

  A single row whose id names another title is more likely a title the supplier
  corrected, so outside a renumbering it stays put and the upsert renames it.

  A title listed with several release years, when nothing says which one the row
  is, has no single right match and is left unmatched.

  The steps are separate statements on purpose: a catalog has tens of thousands
  of rows, and stopping halfway is harmless because the next sync matches by
  title again.
  """

  import Ecto.Query, warn: false

  alias Streamix.Iptv.{CatalogItemRedirect, Movie}
  alias Streamix.Iptv.Sync.UpstreamIdentity
  alias Streamix.Repo

  require Logger

  @batch_size 1_000
  @stages [:name, :title, :loose]

  # Fewer changed titles than this are corrections by the supplier.
  @renumbered_rows 50
  @renumbered_share 0.1

  @type result :: %{
          moved: non_neg_integer(),
          merged: non_neg_integer(),
          parked: non_neg_integer(),
          renumbered?: boolean()
        }

  @doc """
  Moves the provider's rows to the ids `entries` lists their titles under.

  Takes the same options as `ContentUpsert.upsert_batched/5` and must run right
  before it.
  """
  @spec reconcile([map()], pos_integer(), keyword()) :: result()
  def reconcile(entries, provider_id, opts) do
    schema = Keyword.fetch!(opts, :schema)
    field = Keyword.fetch!(opts, :stream_id_field)
    attrs_fn = Keyword.fetch!(opts, :attrs_fn)

    plan =
      plan(
        stored_rows(schema, field, provider_id),
        listed_titles(entries, field, attrs_fn, provider_id)
      )

    CatalogItemRedirect.record(plan.merges)
    park(schema, field, plan.parked)
    move(schema, field, plan.moves)

    result = %{
      moved: length(plan.moves),
      merged: length(plan.merges),
      parked: length(plan.parked),
      renumbered?: plan.renumbered?
    }

    log(result, schema, provider_id)
    result
  end

  defp stored_rows(schema, field, provider_id) do
    schema
    |> where([row], row.provider_id == ^provider_id)
    |> select([row], %{
      id: row.id,
      upstream_id: field(row, ^field),
      name: row.name,
      year: row.year,
      tmdb_id: row.tmdb_id,
      catalog_item_id: row.catalog_item_id
    })
    |> Repo.all()
    |> Enum.map(&Map.put(&1, :identity, UpstreamIdentity.new(&1)))
  end

  defp listed_titles(entries, field, attrs_fn, provider_id) do
    now = DateTime.utc_now(:second)

    for entry <- entries,
        attrs = attrs_fn.(entry, provider_id, now),
        into: %{},
        do: {Map.fetch!(attrs, field), UpstreamIdentity.new(attrs)}
  end

  defp plan(rows, listed) do
    {settled, unsettled} =
      Enum.split_with(rows, fn row ->
        listed_title = listed[row.upstream_id]
        listed_title != nil and UpstreamIdentity.same_work?(row.identity, listed_title)
      end)

    displaced = Enum.filter(unsettled, &Map.has_key?(listed, &1.upstream_id))
    renumbered? = renumbered?(length(displaced), length(settled))

    state = %{
      survivors: Map.new(settled, &{&1.upstream_id, &1}),
      moves: [],
      merges: []
    }

    {state, unmatched} =
      Enum.reduce(@stages, {state, best_first(unsettled)}, &match(&1, &2, listed))

    corrected = if renumbered?, do: MapSet.new(), else: corrected_ids(unmatched, listed, state)
    parked = for row <- displaced, not MapSet.member?(corrected, row.id), do: row.id

    %{moves: state.moves, merges: state.merges, parked: parked, renumbered?: renumbered?}
  end

  # Rows that keep their id under its new title, unless another row took it.
  defp corrected_ids(unmatched, listed, state) do
    for row <- unmatched,
        Map.has_key?(listed, row.upstream_id),
        not Map.has_key?(state.survivors, row.upstream_id),
        into: MapSet.new(),
        do: row.id
  end

  defp renumbered?(displaced, settled) do
    displaced >= @renumbered_rows and displaced >= @renumbered_share * (displaced + settled)
  end

  # The first row to reach a title keeps it: enriched rows go ahead of bare
  # ones, and newer ahead of older.
  defp best_first(rows), do: Enum.sort_by(rows, &{is_nil(&1.tmdb_id), -&1.id})

  defp match(stage, {state, rows}, listed) do
    index =
      for {upstream_id, identity} <- Enum.sort(listed),
          identity.reliable?,
          key <- listed_keys(stage, identity),
          reduce: %{} do
        index ->
          Map.update(index, key, [{upstream_id, identity}], &[{upstream_id, identity} | &1])
      end

    {state, unmatched} =
      Enum.reduce(rows, {state, []}, fn row, {state, unmatched} ->
        case candidates(stage, row.identity, index) do
          [] -> {state, [row | unmatched]}
          upstream_ids -> {claim(state, row, upstream_ids), unmatched}
        end
      end)

    {state, Enum.reverse(unmatched)}
  end

  defp listed_keys(:name, identity), do: Enum.uniq([identity.whole, identity.title])
  defp listed_keys(stage, identity), do: [Map.fetch!(identity, stage)]

  defp candidates(_stage, %{reliable?: false}, _index), do: []

  # A name that is another one plus its year needs no further check of years.
  defp candidates(:name, identity, index) do
    index |> Map.get(identity.whole, []) |> choose_year(identity)
  end

  defp candidates(stage, identity, index) do
    index
    |> Map.get(Map.fetch!(identity, stage), [])
    |> Enum.filter(fn {_id, other} -> UpstreamIdentity.compatible?(identity, other) end)
    |> choose_year(identity)
  end

  defp choose_year(listed, identity) do
    exact = Enum.filter(listed, fn {_id, other} -> other.year == identity.hint end)

    years =
      for {_id, %{year: year}} <- listed, year != nil, uniq: true, do: year

    cond do
      identity.hint != nil and exact != [] -> ids(exact)
      length(years) > 1 -> []
      true -> ids(listed)
    end
  end

  defp ids(listed), do: listed |> Enum.map(fn {id, _identity} -> id end) |> Enum.sort()

  defp claim(state, row, upstream_ids) do
    case Enum.find(upstream_ids, &(not Map.has_key?(state.survivors, &1))) do
      nil ->
        survivor = Map.fetch!(state.survivors, hd(upstream_ids))
        %{state | merges: [{row.catalog_item_id, survivor.catalog_item_id} | state.merges]}

      upstream_id ->
        %{
          state
          | survivors: Map.put(state.survivors, upstream_id, row),
            moves: [%{id: row.id, upstream_id: upstream_id} | state.moves]
        }
    end
  end

  # Frees the listed ids first, so that no move runs into the unique index.
  defp park(schema, field, ids) do
    updates = [{field, dynamic([row], fragment("- ?", row.id))}]

    for batch <- Enum.chunk_every(ids, @batch_size) do
      from(row in schema, where: row.id in ^batch, update: [set: ^updates])
      |> Repo.update_all([])
    end
  end

  defp move(schema, field, moves) do
    updates = [{field, dynamic([_row, move], move.upstream_id)} | revived(schema)]
    types = %{id: :integer, upstream_id: :integer}

    for batch <- Enum.chunk_every(moves, @batch_size) do
      from(row in schema,
        join: move in values(batch, types),
        on: row.id == move.id,
        update: [set: ^updates]
      )
      |> Repo.update_all([])
    end
  end

  # A movie quarantined under its previous id gets another chance.
  defp revived(Movie), do: [dead_since: nil]
  defp revived(_schema), do: []

  defp log(%{moved: 0, merged: 0, parked: 0}, _schema, _provider_id), do: :ok

  defp log(result, schema, provider_id) do
    Logger.info(
      "[Sync] provider #{provider_id} lists #{inspect(schema)} titles under other ids: " <>
        "moved #{result.moved}, merged #{result.merged}, parked #{result.parked}"
    )
  end
end
