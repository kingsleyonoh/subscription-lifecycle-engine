defmodule SLE.Jobs.ReconSyncJob do
  @moduledoc """
  Oban cron worker that syncs paid invoices to the Recon Engine.

  Runs every 6 hours on the `:ecosystem` queue. Finds paid invoices
  with `synced_to_recon = false` (bounded batch), transforms them into
  the Recon transaction format using preloaded associations, and sends
  them as a batch via `SLE.Ecosystem.sync_transactions/1`.

  On success: marks invoices `synced_to_recon = true`.
  On failure: leaves `synced_to_recon = false` (retry next cycle).

  Queue: `:ecosystem`, max attempts: 3.
  """

  use Oban.Worker, queue: :ecosystem, max_attempts: 3

  require Logger

  import Ecto.Query

  alias SLE.Billing.Invoice
  alias SLE.Ecosystem
  alias SLE.Repo

  @batch_limit 200

  @impl Oban.Worker
  @spec perform(Oban.Job.t()) :: :ok
  def perform(%Oban.Job{}) do
    invoices = fetch_unsynced_invoices()

    if Enum.empty?(invoices) do
      Logger.info("ReconSyncJob: no unsynced invoices to sync")
      :ok
    else
      sync_batch(invoices)
    end
  end

  defp fetch_unsynced_invoices do
    Invoice
    |> where([i], i.status == "paid" and i.synced_to_recon == false)
    |> order_by([i], asc: i.inserted_at, asc: i.id)
    |> limit(@batch_limit)
    |> preload([:customer, :subscription])
    |> Repo.all()
  end

  defp sync_batch(invoices) do
    transactions = Enum.map(invoices, &build_transaction/1)

    case Ecosystem.sync_transactions(transactions) do
      {:ok, _response} ->
        mark_synced(invoices)
        Logger.info("ReconSyncJob: synced #{length(invoices)} invoices")

      {:error, reason} ->
        Logger.warning("ReconSyncJob: sync failed: #{inspect(reason)}, will retry next cycle")

      :ok ->
        # Feature flag disabled — facade returns :ok
        Logger.info("ReconSyncJob: recon engine disabled, skipping")
    end

    :ok
  end

  defp build_transaction(invoice) do
    customer_email = if(invoice.customer, do: invoice.customer.email)
    subscription_id = if(invoice.subscription, do: invoice.subscription.stripe_subscription_id)

    %{
      reference: invoice.stripe_invoice_id,
      amount: invoice.amount_paid_cents,
      currency: invoice.currency,
      type: "credit",
      source: "stripe",
      date: format_datetime(invoice.paid_at),
      metadata: %{
        stripe_charge_id: invoice.stripe_charge_id,
        subscription_id: subscription_id,
        customer_email: customer_email
      }
    }
  end

  defp mark_synced(invoices) do
    ids = Enum.map(invoices, & &1.id)

    Invoice
    |> where([i], i.id in ^ids)
    |> Repo.update_all(set: [synced_to_recon: true])
  end

  defp format_datetime(nil), do: nil
  defp format_datetime(%DateTime{} = dt), do: DateTime.to_iso8601(dt)
end
