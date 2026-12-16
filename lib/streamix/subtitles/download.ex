defmodule Streamix.Subtitles.Download do
  @moduledoc "Public subtitle downloads with pinned destinations, bounded bodies and per-hop authorization."
  alias Streamix.Hls.Fetch

  def fetch(url, http_options \\ []) do
    case Fetch.fetch(url, [], timeout: 10_000, http_options: http_options) do
      {:ok, %{status: 200, body: body}} when is_binary(body) and byte_size(body) > 0 ->
        {:ok, body}

      {:ok, %{status: status}} ->
        {:error, {:download_failed, status}}

      {:error, reason} ->
        {:error, reason}
    end
  end
end
