defmodule SLEWeb.WebhookControllerTransactionTest do
  @moduledoc """
  Regression tests verifying transactional webhook insert + Oban enqueue rollback.
  """

  use SLEWeb.ConnCase, async: false

  import SLE.Factory

  alias SLE.Repo
  alias SLE.Subscriptions.SubscriptionEvent
  alias SLE.Webhooks.Idempotency

  setup do
    SLEWeb.Plugs.RateLimit.reset_all()

    unique = :crypto.strong_rand_bytes(16) |> Base.encode16(case: :lower)
    api_key = "sle_live_" <> unique
    hash = :crypto.hash(:sha256, api_key) |> Base.encode16(case: :lower)
    prefix = String.slice(api_key, 0, 13)

    tenant = insert(:tenant, api_key_hash: hash, api_key_prefix: prefix)

    on_exit(fn ->
      Application.delete_env(:sle, :oban_multi_inserter)
    end)

    {:ok, tenant: tenant, api_key: api_key}
  end

  test "rolls back subscription_event on Oban.insert failure so retry succeeds", %{
    conn: conn,
    api_key: api_key,
    tenant: tenant
  } do
    Application.put_env(:sle, :oban_multi_inserter, fn multi, name, _fun ->
      Ecto.Multi.run(multi, name, fn _repo, _changes ->
        {:error, :queue_unavailable}
      end)
    end)

    payload = %{
      "id" => "evt_rollback_001",
      "type" => "invoice.paid",
      "data" => %{
        "object" => %{
          "id" => "in_rollback_001",
          "status" => "paid",
          "amount_due" => 1000,
          "amount_paid" => 1000
        }
      }
    }

    fail_conn =
      conn
      |> put_req_header("x-api-key", api_key)
      |> put_req_header("content-type", "application/json")
      |> post("/api/webhook-handler", payload)

    assert json_response(fail_conn, 503)

    # Transaction rolled back: no orphan processed_at: nil row remains
    assert Repo.get_by(SubscriptionEvent,
             tenant_id: tenant.id,
             stripe_event_id: "evt_rollback_001"
           ) == nil

    assert {:ok, :new} = Idempotency.check(tenant.id, "evt_rollback_001")

    # Restore default Oban.insert/3 and retry the same webhook event
    Application.delete_env(:sle, :oban_multi_inserter)

    retry_conn =
      build_conn()
      |> put_req_header("x-api-key", api_key)
      |> put_req_header("content-type", "application/json")
      |> post("/api/webhook-handler", payload)

    resp = json_response(retry_conn, 200)
    assert resp["received"] == true
    refute Map.has_key?(resp, "status")

    event =
      Repo.get_by(SubscriptionEvent,
        tenant_id: tenant.id,
        stripe_event_id: "evt_rollback_001"
      )

    assert event != nil
    assert event.processed_at != nil
  end
end
