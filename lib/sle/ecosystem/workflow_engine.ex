defmodule SLE.Ecosystem.WorkflowEngine do
  @moduledoc """
  HTTP client for the Workflow Automation Engine.

  Implements `SLE.Ecosystem.WorkflowEngineBehaviour`.

  Posts trigger data to execute a specific workflow by ID.
  Returns `{:ok, execution_id}` or `{:error, reason}`.
  """

  @behaviour SLE.Ecosystem.WorkflowEngineBehaviour

  require Logger

  @timeout 10_000
  @valid_workflow_id ~r/\A[a-zA-Z0-9_-]+\z/

  @impl true
  @spec execute_workflow(String.t(), map()) :: {:ok, String.t() | nil} | {:error, term()}
  def execute_workflow(workflow_id, trigger_data) do
    with {:ok, url, api_key} <- fetch_config(),
         {:ok, encoded_id} <- validate_workflow_id(workflow_id) do
      body = Jason.encode!(%{trigger_data: trigger_data})

      case Req.post("#{url}/api/workflows/#{encoded_id}/execute",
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
          handle_success_body(resp_body, workflow_id)

        {:ok, %{status: status}} ->
          Logger.warning("WorkflowEngine: #{workflow_id} returned #{status}")
          {:error, {:http_error, status}}

        {:error, reason} ->
          Logger.warning("WorkflowEngine: #{workflow_id} failed: #{sanitize_reason(reason)}")
          {:error, sanitize_reason_term(reason)}
      end
    end
  end

  defp handle_success_body(%{"execution_id" => id}, workflow_id) do
    Logger.info("WorkflowEngine: executed #{workflow_id} -> #{id}")
    {:ok, id}
  end

  defp handle_success_body(%{} = _map, workflow_id) do
    Logger.info("WorkflowEngine: executed #{workflow_id} -> nil")
    {:ok, nil}
  end

  defp handle_success_body(body, workflow_id) when is_binary(body) do
    case Jason.decode(body) do
      {:ok, %{} = map} ->
        execution_id = Map.get(map, "execution_id")
        Logger.info("WorkflowEngine: executed #{workflow_id} -> #{execution_id}")
        {:ok, execution_id}

      {:ok, _other} ->
        Logger.warning("WorkflowEngine: unexpected JSON response shape")
        {:error, :invalid_response}

      {:error, _reason} ->
        Logger.warning("WorkflowEngine: invalid JSON in response body")
        {:error, :invalid_response}
    end
  end

  defp handle_success_body(_resp_body, _workflow_id) do
    Logger.warning("WorkflowEngine: unexpected response body type")
    {:error, :invalid_response}
  end

  defp validate_workflow_id(workflow_id) when is_binary(workflow_id) do
    if Regex.match?(@valid_workflow_id, workflow_id) do
      {:ok, URI.encode_www_form(workflow_id)}
    else
      Logger.warning("WorkflowEngine: invalid workflow_id format")
      {:error, :invalid_workflow_id}
    end
  end

  defp validate_workflow_id(_) do
    Logger.warning("WorkflowEngine: invalid workflow_id format")
    {:error, :invalid_workflow_id}
  end

  defp fetch_config do
    url = Application.get_env(:sle, :workflow_engine_url)
    api_key = Application.get_env(:sle, :workflow_engine_api_key)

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
        Logger.warning("WorkflowEngine: missing or invalid URL configuration")
        {:error, :missing_config}
    end
  end

  defp validate_url(_) do
    Logger.warning("WorkflowEngine: missing or invalid URL configuration")
    {:error, :missing_config}
  end

  defp validate_api_key(key) when is_binary(key) do
    if String.trim(key) != "" do
      {:ok, key}
    else
      Logger.warning("WorkflowEngine: missing API key configuration")
      {:error, :missing_config}
    end
  end

  defp validate_api_key(_) do
    Logger.warning("WorkflowEngine: missing API key configuration")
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
