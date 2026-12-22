defmodule Streamix.Iptv.EmbedProvider do
  @moduledoc false

  import Ecto.Query

  alias Streamix.Iptv.Provider
  alias Streamix.Repo

  @type definition :: %{
          slug: String.t(),
          name: String.t(),
          url: String.t(),
          origin: String.t(),
          movie_template: String.t(),
          episode_template: String.t()
        }

  @spec enabled?() :: boolean()
  def enabled?, do: Keyword.get(config(), :enabled, false)

  @spec ensure_exists() ::
          {:ok, [Provider.t()] | :disabled} | {:error, Ecto.Changeset.t()}
  def ensure_exists do
    if enabled?(), do: ensure_providers(definitions()), else: {:ok, :disabled}
  end

  defp ensure_providers(definitions) do
    definitions
    |> Enum.reduce_while({:ok, []}, fn definition, {:ok, providers} ->
      case ensure_provider(definition) do
        {:ok, provider} -> {:cont, {:ok, [provider | providers]}}
        {:error, _changeset} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, providers} -> {:ok, Enum.reverse(providers)}
      error -> error
    end
  end

  @spec list() :: [Provider.t()]
  def list do
    if enabled?(), do: list_enabled(), else: []
  end

  defp list_enabled do
    providers_by_slug =
      Provider
      |> where([provider], provider.provider_type == :embed and provider.is_system == true)
      |> Repo.all()
      |> Map.new(&{slug(&1), &1})

    Enum.flat_map(definitions(), fn definition ->
      case Map.get(providers_by_slug, definition.slug) do
        %{is_active: true} = provider -> [merge_definition(provider, definition)]
        _unavailable -> []
      end
    end)
  end

  defp ensure_provider(definition) do
    case Repo.get_by(Provider,
           url: definition.url,
           provider_type: :embed,
           is_system: true
         ) do
      nil -> create_provider(definition)
      provider -> {:ok, provider}
    end
  end

  defp create_provider(definition) do
    attrs = %{
      name: definition.name,
      url: definition.url,
      provider_type: :embed,
      is_system: true,
      visibility: :global,
      is_active: true,
      server_info: %{"slug" => definition.slug}
    }

    %Provider{}
    |> Provider.changeset(attrs)
    |> Repo.insert(on_conflict: :nothing)
    |> case do
      {:ok, _provider} ->
        {:ok,
         Repo.get_by!(Provider,
           url: definition.url,
           provider_type: :embed,
           is_system: true
         )}

      error ->
        error
    end
  end

  defp merge_definition(provider, definition) do
    server_info = %{
      "slug" => definition.slug,
      "origin" => definition.origin,
      "movie_template" => definition.movie_template,
      "episode_template" => definition.episode_template
    }

    %{provider | name: definition.name, url: definition.url, server_info: server_info}
  end

  defp slug(provider), do: get_in(provider.server_info || %{}, ["slug"])

  defp definitions do
    config()
    |> Keyword.get(:providers, [])
    |> Enum.map(&Map.new/1)
  end

  defp config, do: Application.get_env(:streamix, :embed_providers, [])
end
