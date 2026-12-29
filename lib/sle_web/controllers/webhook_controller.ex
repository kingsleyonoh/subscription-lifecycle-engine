defmodule SLEWeb.WebhookController do
  @moduledoc """
  Handles incoming webhook events from the Webhook Ingestion Engine.

  ## Endpoint

    * `POST /api/webhook-handler` — receive Stripe event, check
      idempotency, insert event record, enqueue processor job.

  ## Flow

  1. Extract `id` and `type` from JSON body
  2. Check idempotency (tenant_id + stripe_event_id)
  3. If duplicate (processed) -> return 200 with status "duplicate"
  4. If processing (in progress) -> return 200 with status "processing"
  5. If new -> insert subscription_event, enqueue EventProcessorJob
  6. Return 200 with `{ "received": true }`
  """

  use SLEWeb, :controller

  alias SLE.Jobs.EventProcessorJob
  alias SLE.Repo
  alias SLE.Subscriptions.SubscriptionEvent
  alias SLE.Webhooks.Idempotency

  action_fallback SLEWeb.FallbackController

  @doc """
  POST /api/webhook-handler

  Receives a webhook event and processes it through the idempotency
  and event pipeline.
  """
  @spec handle(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def handle(conn, params) do
    tenant_id = conn.assigns.tenant_id
    stripe_event_id = Map.get(params, "id")
    event_type = Map.get(params, "type")

    with :ok <- validate_required_fields(stripe_event_id, event_type),
         {:ok, result} <- process_event(tenant_id, stripe_event_id, event_type, params) do
      json(conn, result)
    end
  end

  defp validate_required_fields(id, type) when is_binary(id) and is_binary(type) do
    if String.trim(id) != "" and String.trim(type) != "" do
      :ok
    else
      {:error, :bad_request}
    end
  end

  defp validate_required_fields(_, _), do: {:error, :bad_request}

  defp process_event(tenant_id, stripe_event_id, event_type, params) do
    case Idempotency.check(tenant_id, stripe_event_id) do
      {:ok, :duplicate, _event} ->
        {:ok, %{received: true, status: "duplicate"}}

      {:ok, :processing, _event} ->
        {:ok, %{received: true, status: "processing"}}

      {:ok, :new} ->
        insert_and_enqueue(tenant_id, stripe_event_id, event_type, params)
    end
  end

  defp insert_and_enqueue(tenant_id, stripe_event_id, event_type, params) do
    idempotency_key = Idempotency.build_key(tenant_id, stripe_event_id)

    attrs = %{
      tenant_id: tenant_id,
      stripe_event_id: stripe_event_id,
      event_type: event_type,
      payload: params,
      idempotency_key: idempotency_key
    }

    inserter = Application.get_env(:sle, :oban_multi_inserter, &Oban.insert/3)

    multi =
      Ecto.Multi.new()
      |> Ecto.Multi.insert(:event, SubscriptionEvent.changeset(%SubscriptionEvent{}, attrs))
      |> then(fn multi ->
        inserter.(multi, :enqueue_event, fn %{event: event} ->
          EventProcessorJob.new(%{subscription_event_id: event.id})
        end)
      end)

    case Repo.transaction(multi) do
      {:ok, %{event: _event, enqueue_event: _job}} ->
        {:ok, %{received: true}}

      {:error, :event, %Ecto.Changeset{} = changeset, _changes} ->
        if unique_idempotency_error?(changeset) do
          {:ok, %{received: true, status: "duplicate"}}
        else
          {:error, changeset}
        end

      {:error, :enqueue_event, _reason, _changes} ->
        {:error, :service_unavailable}
    end
  end

  defp unique_idempotency_error?(%Ecto.Changeset{errors: errors}) do
    case Keyword.get(errors, :idempotency_key) do
      {_, opts} -> Keyword.get(opts, :constraint) == :unique
      _ -> false
    end
  end
end
