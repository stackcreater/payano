from datetime import datetime, timedelta, timezone
import pytest
from httpx import AsyncClient, ASGITransport

import main


@pytest.fixture
def anyio_backend():
    return "asyncio"


@pytest.fixture(autouse=True)
def reset_mem_db(monkeypatch):
    monkeypatch.setattr(main, "db", None)
    main._MEM_DB.clear()
    for col in ("payani", "paakan", "rides", "notifications", "wallet_transactions"):
        main._MEM_DB[col] = {}
    main.latest_ride_request = None
    yield


def _seed_driver(uid: str, approved: bool = True, upi_id: str = "ravi.paakan@okaxis"):
    main._MEM_DB["paakan"][uid] = {
        "id": f"drv_{uid}",
        "uid": uid,
        "userId": uid,
        "name": "Ravi Paakan",
        "phone": "+919876543210",
        "role": "driver",
        "verificationStatus": "approved" if approved else "pending",
        "isAvailable": True,
        "upi_id": upi_id,
        "upiId": upi_id,
        "walletBalance": 0.0,
        "todayEarnings": 0.0,
        "totalEarnings": 0.0,
        "ridesCompleted": 0,
        "rewardsPoints": 0,
        "vehicle": {
            "vehicleType": "Scooter",
            "modelName": "TVS Jupiter",
            "registrationNumber": "TN30CD9999",
            "color": "Grey",
        },
    }


@pytest.mark.anyio
async def test_complete_ride_lifecycle_otp_geofence_upi_wallet():
    _seed_driver("drv_approved_1", approved=True, upi_id="ravi.paakan@okaxis")
    _seed_driver("drv_approved_2", approved=True, upi_id="other@okaxis")
    _seed_driver("drv_unapproved", approved=False, upi_id="unapproved@okaxis")

    transport = ASGITransport(app=main.app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        # 1. Payani creates ride
        create_resp = await client.post(
            "/rides/create",
            json={
                "passengerId": "payani_1",
                "passengerName": "Ananya",
                "passengerPhone": "+919000000001",
                "pickup": {"latitude": 11.6780, "longitude": 78.1250, "address": "Sona Gate"},
                "destination": {"latitude": 11.6643, "longitude": 78.1460, "address": "Salem Junction"},
                "category": "moto",
            },
        )
        assert create_resp.status_code == 201, create_resp.text
        ride = create_resp.json()["ride"]
        ride_id = ride["id"]
        assert ride["lifecycleStatus"] == "REQUESTED"
        assert ride["startOtp"] is None
        assert ride["estimatedFare"] >= 30.0

        # 2. Unapproved driver cannot view available rides or accept
        unapp_avail = await client.get("/rides/available", params={"driverId": "drv_unapproved"})
        assert unapp_avail.status_code == 403

        unapp_acc = await client.post(
            "/rides/accept",
            json={"rideId": ride_id, "driverId": "drv_unapproved"},
        )
        assert unapp_acc.status_code == 403

        # Approved driver sees available ride
        avail = await client.get("/rides/available", params={"driverId": "drv_approved_1"})
        assert avail.status_code == 200
        assert any(r["id"] == ride_id for r in avail.json()["rides"])

        # Approved driver accepts; second driver gets 409 Conflict
        acc1 = await client.post(
            "/rides/accept",
            json={"rideId": ride_id, "driverId": "drv_approved_1"},
        )
        assert acc1.status_code == 200
        assert acc1.json()["lifecycleStatus"] == "ACCEPTED"

        acc2 = await client.post(
            "/rides/accept",
            json={"rideId": ride_id, "driverId": "drv_approved_2"},
        )
        assert acc2.status_code == 409

        # 3. Pickup arrival outside geofence fails; inside geofence succeeds & sends OTP to Payani only
        far_arrive = await client.post(
            f"/rides/{ride_id}/arrive-pickup",
            json={"driverId": "drv_approved_1", "latitude": 11.7000, "longitude": 78.2000},
        )
        assert far_arrive.status_code == 400

        ok_arrive = await client.post(
            f"/rides/{ride_id}/arrive-pickup",
            json={"driverId": "drv_approved_1", "latitude": 11.6782, "longitude": 78.1251},
        )
        assert ok_arrive.status_code == 200
        assert ok_arrive.json()["rideStatus"] == "ARRIVED"
        assert "otp" not in ok_arrive.json()
        assert "startOtp" not in ok_arrive.json()

        # Verify OTP was sent to Payani notifications
        notifs = await client.get("/notifications/payani_1")
        assert notifs.status_code == 200
        otp_notifs = [n for n in notifs.json()["notifications"] if (n.get("data") or {}).get("otp")]
        assert len(otp_notifs) == 1
        real_otp = otp_notifs[0]["data"]["otp"]
        assert len(real_otp) == 4 and real_otp.isdigit()

        # Repeated arrive call before expiry must NOT regenerate OTP
        repeat_arrive = await client.post(
            f"/rides/{ride_id}/arrive-pickup",
            json={"driverId": "drv_approved_1", "latitude": 11.6782, "longitude": 78.1251},
        )
        assert repeat_arrive.status_code == 200
        assert main._MEM_DB["rides"][ride_id]["startOtp"] == real_otp

        # 4. OTP verification: reject wrong driver, reject hardcoded bypasses, accept real OTP, reject reuse
        wrong_drv_pin = await client.post(
            "/rides/verify-pin",
            json={"rideId": ride_id, "driverId": "drv_approved_2", "pin": real_otp},
        )
        assert wrong_drv_pin.status_code == 403

        if real_otp != "0000":
            bypass_0000 = await client.post(
                "/rides/verify-pin",
                json={"rideId": ride_id, "driverId": "drv_approved_1", "pin": "0000"},
            )
            assert bypass_0000.status_code == 400
        if real_otp != "1234":
            bypass_1234 = await client.post(
                "/rides/verify-pin",
                json={"rideId": ride_id, "driverId": "drv_approved_1", "pin": "1234"},
            )
            assert bypass_1234.status_code == 400

        verify_ok = await client.post(
            "/rides/verify-pin",
            json={"rideId": ride_id, "driverId": "drv_approved_1", "pin": real_otp},
        )
        assert verify_ok.status_code == 200
        assert verify_ok.json()["lifecycleStatus"] == "STARTED"

        # OTP reuse blocked
        reuse_pin = await client.post(
            "/rides/verify-pin",
            json={"rideId": ride_id, "driverId": "drv_approved_1", "pin": real_otp},
        )
        assert reuse_pin.status_code == 409

        # 5. Destination arrival detection (does not auto-complete)
        far_dest = await client.post(
            f"/rides/{ride_id}/arrive-destination",
            json={"driverId": "drv_approved_1", "latitude": 11.6780, "longitude": 78.1250},
        )
        assert far_dest.status_code == 400

        ok_dest = await client.post(
            f"/rides/{ride_id}/arrive-destination",
            json={"driverId": "drv_approved_1", "latitude": 11.6644, "longitude": 78.1461, "accuracyMeters": 12.0},
        )
        assert ok_dest.status_code == 200
        assert ok_dest.json()["rideStatus"] == "DESTINATION_REACHED"
        assert main._MEM_DB["rides"][ride_id]["isPaid"] is False

        # 6. End ride -> AWAITING_PAYMENT + UPI QR deep link
        end_resp = await client.post(
            f"/api/rides/{ride_id}/complete",
            json={"driverId": "drv_approved_1"},
        )
        assert end_resp.status_code == 200, end_resp.text
        end_data = end_resp.json()
        assert end_data["rideStatus"] == "AWAITING_PAYMENT"
        assert end_data["lifecycleStatus"] == "COMPLETED_PENDING_PAYMENT"
        assert "pa=ravi.paakan@okaxis" in end_data["upi"]["deepLink"]
        fare = end_data["finalFare"]
        expected_earnings = round(fare * 0.85, 2)

        # 7. Payment reference submission -> PAYMENT_PENDING
        verify_pay = await client.post(
            f"/api/rides/{ride_id}/verify-payment",
            json={"passengerId": "payani_1", "transactionRef": "UTR9988776655", "amount": fare},
        )
        assert verify_pay.status_code == 200
        assert verify_pay.json()["payment_status"] == "PAYMENT_PENDING"

        # 8. Confirm payment -> COMPLETED + atomic wallet credit once
        confirm1 = await client.post(
            f"/api/rides/{ride_id}/confirm-payment",
            json={"driverId": "drv_approved_1"},
        )
        assert confirm1.status_code == 200, confirm1.text
        c_data = confirm1.json()
        assert c_data["status"] == "COMPLETED"
        assert c_data["walletCredited"] is True
        assert c_data["driverEarnings"] == expected_earnings

        # Duplicate confirm payment blocked with 409 and wallet not double-credited
        confirm2 = await client.post(
            f"/api/rides/{ride_id}/confirm-payment",
            json={"driverId": "drv_approved_1"},
        )
        assert confirm2.status_code == 409

        # 9. Check Paakan wallet & ledger
        wallet_resp = await client.get("/api/driver/wallet/drv_approved_1")
        assert wallet_resp.status_code == 200
        w = wallet_resp.json()
        assert w["walletBalance"] == expected_earnings
        assert w["todayEarnings"] == expected_earnings
        assert w["ridesCompleted"] == 1
        assert w["rewardsPoints"] == 10
        assert len(w["transactions"]) == 1
        assert w["transactions"][0]["rideId"] == ride_id
        assert w["transactions"][0]["paymentReference"] == "UTR9988776655"


@pytest.mark.anyio
async def test_otp_expiry_and_retry_limit():
    _seed_driver("drv_1", approved=True)
    ride_id = "ride_otp_exp_1"
    main._MEM_DB["rides"][ride_id] = {
        "id": ride_id,
        "passengerId": "p_1",
        "driverId": "drv_1",
        "status": "ARRIVED",
        "startOtp": "5678",
        "otpVerified": False,
        "otpAttempts": 0,
        "otpExpiresAt": (datetime.now(timezone.utc) - timedelta(minutes=1)).isoformat(),
    }

    transport = ASGITransport(app=main.app)
    async with AsyncClient(transport=transport, base_url="http://test") as client:
        exp_resp = await client.post(
            "/rides/verify-pin",
            json={"rideId": ride_id, "driverId": "drv_1", "pin": "5678"},
        )
        assert exp_resp.status_code == 400
        assert "expired" in exp_resp.json()["detail"].lower()

        # Test retry limit
        main._MEM_DB["rides"][ride_id]["otpExpiresAt"] = (
            datetime.now(timezone.utc) + timedelta(minutes=5)
        ).isoformat()
        for _ in range(main.RIDE_OTP_MAX_ATTEMPTS):
            bad = await client.post(
                "/rides/verify-pin",
                json={"rideId": ride_id, "driverId": "drv_1", "pin": "9999"},
            )
            assert bad.status_code == 400

        locked = await client.post(
            "/rides/verify-pin",
            json={"rideId": ride_id, "driverId": "drv_1", "pin": "5678"},
        )
        assert locked.status_code == 429
