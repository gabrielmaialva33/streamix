defmodule Streamix.Iptv.EmbedProviderTest do
  use Streamix.DataCase, async: false

  alias Streamix.Providers

  @definitions [
    %{
      slug: "test-binge",
      name: "Binge teste",
      url: "https://binge.example.test",
      origin: "https://binge.example.test",
      movie_template: "https://binge.example.test/movie/{id}",
      episode_template: "https://binge.example.test/tv/{id}/{season}/{episode}"
    },
    %{
      slug: "test-viduki",
      name: "Viduki teste",
      url: "https://viduki.example.test",
      origin: "https://viduki.example.test",
      movie_template: "https://viduki.example.test/1/movie/{id}",
      episode_template: "https://viduki.example.test/1/tv/{id}/{season}/{episode}"
    }
  ]

  setup do
    original = Application.get_env(:streamix, :embed_providers, [])

    Application.put_env(:streamix, :embed_providers,
      enabled: true,
      providers: @definitions
    )

    on_exit(fn -> Application.put_env(:streamix, :embed_providers, original) end)
    :ok
  end

  test "bootstraps credential-less system providers idempotently in configured order" do
    assert {:ok, first} = Providers.ensure_embed_providers()
    assert {:ok, second} = Providers.ensure_embed_providers()
    assert Enum.map(first, & &1.id) == Enum.map(second, & &1.id)

    providers = Providers.list_embed_providers()
    assert Enum.map(providers, & &1.name) == ["Binge teste", "Viduki teste"]
    assert Enum.all?(providers, &(&1.provider_type == :embed and &1.is_system))
    assert Enum.all?(providers, &(&1.visibility == :global and &1.is_active))
    assert Enum.all?(providers, &(is_nil(&1.username) and is_nil(&1.password)))

    assert List.first(providers).server_info["movie_template"] ==
             "https://binge.example.test/movie/{id}"
  end

  test "omits disabled rows and all providers when the feature is disabled" do
    assert {:ok, [provider | _]} = Providers.ensure_embed_providers()

    provider
    |> Ecto.Changeset.change(is_active: false)
    |> Repo.update!()

    assert Enum.map(Providers.list_embed_providers(), & &1.name) == ["Viduki teste"]

    Application.put_env(:streamix, :embed_providers, enabled: false, providers: @definitions)
    assert Providers.list_embed_providers() == []
    assert Providers.ensure_embed_providers() == {:ok, :disabled}
  end
end
