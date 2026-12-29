defmodule SLE.Ecosystem.ReconEngine do
  @moduledoc """
  HTTP client for the Transaction Reconciliation Engine.

  Implements `SLE.Ecosystem.ReconEngineBehaviour`.

  Posts a batch of transactions for reconciliation.
  Returns `{:ok, response_body}` or `{:error, reason}`.
  Graceful degradation: if offline, logs and returns error
  (caller marks synced_to_recon = false).
  """

  @behaviour SLE.Ecosystem.ReconEngineBehaviour

  require Logger

  @timeout 10_000

  @impl true
  @spec sync_transactions(list(map())) :: {:ok, map()} | {:error, term()}
  def sync_transactions(transactions) do
    with {:ok, url, api_key} <- fetch_config() do
      body = Jason.encode!(%{transactions: transactions})

      case Req.post("#{url}/api/v1/transactions/ingest/batch",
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
        {:ok, %{status: status, body: resp_body}} when status in 200..299 ->
          handle_success_body(resp_body, length(transactions))

        {:ok, %{status: status}} ->
          Logger.warning("ReconEngine: batch ingest returned #{status}")
          {:error, {:http_error, status}}

        {:error, reason} ->
          Logger.warning("ReconEngine: batch ingest failed: #{sanitize_reason(reason)}")
          {:error, sanitize_reason_term(reason)}
      end
    end
  end

  defp handle_success_body(%{} = map, count) do
    Logger.info("ReconEngine: synced #{count} transactions")
    {:ok, map}
  end

  defp handle_success_body(body, count) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, %{} = map} ->
        Logger.info("ReconEngine: synced #{count} transactions")
        {:ok, map}

      {:ok, _other} ->
        Logger.warning("ReconEngine: unexpected JSON response shape")
        {:error, :invalid_response}

      {:error, _reason} ->
        Logger.warning("ReconEngine: invalid JSON in response body")
        {:error, :invalid_response}
    end
  end

  defp handle_success_body(_, _count) do
    Logger.warning("ReconEngine: unexpected response body type")
    {:error, :invalid_response}
  end

  defp fetch_config do
    url = Application.get_env(:sle, :recon_engine_url)
    api_key = Application.get_env(:sle, :recon_engine_api_key)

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
        Logger.warning("ReconEngine: missing or invalid URL configuration")
        {:error, :missing_config}
    end
  end

  defp validate_url(_) do
    Logger.warning("ReconEngine: missing or invalid URL configuration")
    {:error, :missing_config}
  end

  defp validate_api_key(key) when is_binary(key) do
    if String.trim(key) != "" do
      {:ok, key}
    else
      Logger.warning("ReconEngine: missing API key configuration")
      {:error, :missing_config}
    end
  end

  defp validate_api_key(_) do
    Logger.warning("ReconEngine: missing API key configuration")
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
