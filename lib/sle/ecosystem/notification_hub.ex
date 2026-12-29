defmodule SLE.Ecosystem.NotificationHub do
  @moduledoc """
  HTTP client for the Event-Driven Notification Hub.

  Implements `SLE.Ecosystem.NotificationHubBehaviour`.

  Fire-and-forget: catches all exceptions, logs errors, never raises.
  Uses 5-second timeout.
  """

  @behaviour SLE.Ecosystem.NotificationHubBehaviour

  require Logger

  @timeout 5_000

  @impl true
  @spec send_event(String.t(), map()) :: :ok | {:error, term()}
  def send_event(event_type, payload) do
    case fetch_config() do
      {:ok, url, api_key} ->
        do_send_event(url, api_key, event_type, payload)

      {:error, :missing_config} ->
        Logger.warning("NotificationHub: missing or invalid configuration, skipping #{event_type}")
        :ok
    end
  rescue
    error ->
      Logger.error("NotificationHub: unexpected error: #{inspect(error.__struct__)}")
      :ok
  end

  defp do_send_event(url, api_key, event_type, payload) do
    event_id = "#{event_type}-#{Ecto.UUID.generate()}"

    body =
      Jason.encode!(%{
        event_type: event_type,
        event_id: event_id,
        payload: payload
      })

    case Req.post("#{url}/api/events",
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
        Logger.info("NotificationHub: sent #{event_type} (#{event_id})")
        :ok

      {:ok, %{status: status}} ->
        Logger.warning("NotificationHub: #{event_type} returned #{status}")
        :ok

      {:error, reason} ->
        Logger.warning("NotificationHub: #{event_type} failed: #{sanitize_reason(reason)}")
        :ok
    end
  end

  defp fetch_config do
    url = Application.get_env(:sle, :notification_hub_url)
    api_key = Application.get_env(:sle, :notification_hub_api_key)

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
        {:error, :missing_config}
    end
  end

  defp validate_url(_), do: {:error, :missing_config}

  defp validate_api_key(key) when is_binary(key) do
    if String.trim(key) != "" do
      {:ok, key}
    else
      {:error, :missing_config}
    end
  end

  defp validate_api_key(_), do: {:error, :missing_config}

  defp sanitize_reason(%{reason: reason}) when is_atom(reason), do: Atom.to_string(reason)
  defp sanitize_reason(%{__struct__: mod}), do: inspect(mod)
  defp sanitize_reason(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp sanitize_reason(_), do: "request_failed"
end
