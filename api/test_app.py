import app as orders_app


def client():
    return orders_app.app.test_client()


def test_health_is_ok():
    resp = client().get("/health")
    assert resp.status_code == 200
    assert resp.get_json() == {"status": "ok"}


def test_valid_order_is_accepted():
    resp = client().post("/orders", json={"items": ["book"]})
    body = resp.get_json()
    assert resp.status_code == 202
    assert body["status"] == "queued"
    assert body["orderId"]


def test_order_without_items_is_rejected():
    resp = client().post("/orders", json={})
    assert resp.status_code == 400


def test_client_supplied_order_id_is_kept():
    resp = client().post("/orders", json={"orderId": "abc-1", "items": ["pen"]})
    assert resp.get_json()["orderId"] == "abc-1"


def test_queue_failure_returns_503(monkeypatch):
    class BrokenQueue:
        def send_message(self, **kwargs):
            raise RuntimeError("queue is down")

    monkeypatch.setattr(orders_app, "sqs", BrokenQueue())
    resp = client().post("/orders", json={"items": ["book"]})
    assert resp.status_code == 503
