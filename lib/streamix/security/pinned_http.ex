defmodule Streamix.Security.PinnedHttp do
  @moduledoc """
  One-hop Req transport bound to a freshly authorized IPv4 address.

  Automatic redirects/retries and proxy overrides are disabled. Callers authorize
  each redirect by calling request/2 again. Host, TLS identity and callback URLs
  retain the original origin. Explicit :adapter/:plug options are trusted transport
  injection for fixtures; callers must never populate options from user input.
  IPv6-only targets return :unsupported_address_family.
  """
  alias Streamix.Security.{HttpPoolManager, UrlValidator}

  def request(options, policy_options \\ []) do
    with {:ok, target} <-
           UrlValidator.authorize_url(Keyword.fetch!(options, :url), policy_options) do
      options
      |> Keyword.drop([:finch, :connect_options, :finch_request, :unix_socket, :inet6])
      |> Keyword.merge(redirect: false, retry: false)
      |> Keyword.put_new(:adapter, __MODULE__)
      |> Req.new()
      |> Req.Request.put_private(:pinned_target, target)
      |> Req.Request.put_private(
        :pinned_pool_manager,
        Keyword.get(policy_options, :pool_manager, HttpPoolManager)
      )
      |> Req.request()
    end
  end

  @doc false
  def run(request) do
    target = request.private.pinned_target
    manager = request.private.pinned_pool_manager

    with :ok <- validate_request(request, target),
         {:ok, lease, finch, tag} <- HttpPoolManager.checkout(target, manager) do
      try do
        request |> pin(target, finch, tag) |> Req.Finch.run() |> restore(request)
      after
        release(lease, manager)
      end
    else
      {:error, reason} -> {request, %Req.TransportError{reason: reason}}
    end
  catch
    :exit, _ -> {request, %Req.TransportError{reason: :upstream_pool_unavailable}}
  end

  defp release(lease, manager) do
    HttpPoolManager.release(lease, manager)
  catch
    :exit, _ -> :ok
  end

  defp validate_request(request, target) do
    cond do
      URI.to_string(request.url) != URI.to_string(URI.parse(target.url)) ->
        {:error, :destination_changed}

      request.into != nil and not is_function(request.into, 2) ->
        {:error, :unsupported_stream_mode}

      true ->
        :ok
    end
  end

  defp pin(request, target, finch, tag) do
    numeric_url = %{request.url | host: to_string(:inet.ntoa(target.ip)), authority: nil}
    original_url = request.url
    into = wrap_into(request.into, original_url, numeric_url)

    host =
      if target.port == URI.default_port(target.scheme),
        do: target.host,
        else: "#{target.host}:#{target.port}"

    request = Req.Request.put_header(request, "host", host)

    %{
      request
      | url: numeric_url,
        into: into,
        options: Map.put(request.options, :finch, name: finch, pool_tag: tag)
    }
  end

  defp wrap_into(nil, _, _), do: nil

  defp wrap_into(callback, original, numeric) do
    fn event, {request, response} ->
      {action, {request, response}} = callback.(event, {%{request | url: original}, response})
      {action, {%{request | url: numeric}, response}}
    end
  end

  defp restore({request, response}, original),
    do: {%{request | url: original.url, into: original.into}, response}
end
