defmodule Streamix.Animezey.Config do
  @moduledoc false

  @default_base_url "https://animezey.download"

  def config do
    Application.get_env(:streamix, :animezey_provider, enabled: false)
  end

  def enabled?, do: config()[:enabled] == true

  def request_options do
    Application.get_env(:streamix, :animezey_request_options, [])
  end

  def base_url do
    Keyword.get(config(), :url, @default_base_url) || @default_base_url
  end

  def credentials do
    %{
      cookie: present(config()[:session_cookie]),
      token: present(config()[:session_token]),
      expires_at: config()[:session_expires_at]
    }
  end

  def configured? do
    %{cookie: cookie, token: token} = credentials()
    is_binary(cookie) or is_binary(token)
  end

  defp present(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp present(_value), do: nil
end
