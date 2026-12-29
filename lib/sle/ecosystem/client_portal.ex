defmodule SLE.Ecosystem.ClientPortal do
  @moduledoc """
  HTTP client for the Client Management Portal.

  Implements `SLE.Ecosystem.ClientPortalBehaviour`.

  Pushes metrics data to the portal for display.
  Returns `:ok` or `{:error, reason}`.
  """

  @behaviour SLE.Ecosystem.ClientPortalBehaviour

  require Logger

  @timeout 10_000

  @impl true
  @spec push_metrics(map()) :: :ok | {:error, term()}
  def push_metrics(metrics) do
    with {:ok, url, api_key} <- fetch_config() do
      body = Jason.encode!(metrics)

      case Req.post("#{url}/api/integration/metrics",
             body: body,
             headers: [
               {"content-type", "application/json"},
               {"x-api-key", api_key}
             ],
             receive_timeout: @timeout,
             connect_options: [timeout: @timeout],
             redirect: false,
             retry: false
           ) do
        {:ok, %{status: status}} when status in 200..299 ->
          Logger.info("ClientPortal: pushed metrics successfully")
          :ok

        {:ok, %{status: status}} ->
          Logger.warning("ClientPortal: metrics push returned #{status}")
          {:error, {:http_error, status}}

        {:error, reason} ->
          Logger.warning("ClientPortal: metrics push failed: #{sanitize_reason(reason)}")
          {:error, sanitize_reason_term(reason)}
      end
    end
  end

  defp fetch_config do
    url = Application.get_env(:sle, :client_portal_url)
    api_key = Application.get_env(:sle, :client_portal_api_key)

    with {:ok, valid_url} <- validate_url(url),
         {:ok, valid_key} <- validate_api_key(api_key) do
      {:ok, valid_url, valid_key}
    end
  end

  defp validate_url(url) when is_binary(url) do
    trimmed = url |> String.trim() |> String.trim_trailing("/")

    case URI.parse(trimmed) do
      %URI{scheme: scheme, host: host}
      when scheme in ["http", "https"] and is_binary(host) and host != "" ->
        {:ok, trimmed}

      _ ->
        Logger.warning("ClientPortal: missing or invalid URL configuration")
        {:error, :missing_config}
    end
  end

  defp validate_url(_) do
    Logger.warning("ClientPortal: missing or invalid URL configuration")
    {:error, :missing_config}
  end

  defp validate_api_key(key) when is_binary(key) do
    if String.trim(key) != "" do
      {:ok, key}
    else
      Logger.warning("ClientPortal: missing API key configuration")
      {:error, :missing_config}
    end
  end

  defp validate_api_key(_) do
    Logger.warning("ClientPortal: missing API key configuration")
    {:error, :missing_config}
  end

  defp sanitize_reason(%{reason: reason}) when is_atom(reason), do: Atom.to_string(reason)
  defp sanitize_reason(%{__struct__: mod}), do: inspect(mod)
  defp sanitize_reason(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp sanitize_reason(_), do: "request_failed"

  defp sanitize_reason_term(%{reason: reason}) when is_atom(reason), do: reason
  defp sanitize_reason_term(%{__struct__: mod}), do: mod
  defp sanitize_reason_term(reason) when is_atom(reason), do: reason
  defp sanitize_reason_term(_), do: :request_failed
end
