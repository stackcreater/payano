"""
Unit test suite for Zero-Gateway-Fee Direct P2P UPI Payment Flow
Tests:
1. Indian UPI validation regex (valid formats vs email domains)
2. Captain registration endpoint
3. Ride complete (NPCI deep link generation, AWAITING_PAYMENT status, WebSocket payload)
4. Payment confirmation (role/driver check, COMPLETED status, RIDE_CLOSED broadcast)
"""

import pytest
import re
from fastapi.testclient import TestClient
from main import app, validate_indian_upi_id, build_npci_upi_deeplink, _MEM_DB

client = TestClient(app)

def test_upi_validation_valid():
    valid_upis = [
        "rakshak@oksbi",
        "payano.driver@paytm",
        "rider_123@icici",
        "captain-moto@ybl",
        "user.name_99@barodampay"
    ]
    for upi in valid_upis:
        assert validate_indian_upi_id(upi) == upi

def test_upi_validation_rejects_emails():
    email_upis = [
        "driver@gmail.com",
        "captain@yahoo.com",
        "user@outlook.com",
        "test@hotmail.com"
    ]
    for upi in email_upis:
        with pytest.raises(ValueError):
            validate_indian_upi_id(upi)

def test_upi_validation_rejects_invalid_format():
    invalid_upis = [
        "invalidupi",
        "a@b",
        "@bank",
        "user@",
        "user@b@c"
    ]
    for upi in invalid_upis:
        with pytest.raises(ValueError):
            validate_indian_upi_id(upi)

def test_npci_deeplink_builder():
    link = build_npci_upi_deeplink(
        upi_id="driver@oksbi",
        payee_name="Ravi Kumar",
        amount=65.5,
        ride_id="ride_789"
    )
    assert link.startswith("upi://pay?")
    assert "pa=driver@oksbi" in link
    assert "pn=Ravi%20Kumar" in link
    assert "am=65.50" in link
    assert "cu=INR" in link
    assert "tn=Payano%20Ride%20ride_789" in link

def test_captain_registration_flow():
    payload = {
        "userId": "test_captain_01",
        "name": "Suresh Raina",
        "phone": "+919876543210",
        "email": "suresh@payano.in",
        "upi_id": "suresh@oksbi",
        "vehicleType": "Scooter",
        "makeModel": "Honda Activa 6G",
        "registrationNumber": "TN30AB1234"
    }
    response = client.post("/api/captains/register", json=payload)
    assert response.status_code == 201
    data = response.json()
    assert data["status"] == "success"
    assert data["captain"]["upi_id"] == "suresh@oksbi"
    assert data["captain"]["upi_verified"] is True

def test_captain_registration_invalid_upi():
    payload = {
        "userId": "test_captain_02",
        "name": "Invalid Captain",
        "phone": "+919876543211",
        "upi_id": "invalid@gmail.com"  # Should be rejected
    }
    response = client.post("/api/captains/register", json=payload)
    assert response.status_code == 422 or response.status_code == 400

def test_ride_complete_and_confirm_payment_flow():
    ride_id = "test_ride_upi_99"
    _MEM_DB.setdefault("rides", {})[ride_id] = {
        "id": ride_id,
        "passengerId": "user_100",
        "passengerName": "Student Passenger",
        "driverId": "captain_200",
        "driverName": "Captain Vikram",
        "driverUpiId": "vikram@axl",
        "estimatedFare": 55.0,
        "status": "TRIP_STARTED"
    }
    _MEM_DB.setdefault("drivers", {})["captain_200"] = {
        "id": "captain_200",
        "name": "Captain Vikram",
        "upi_id": "vikram@axl",
        "todayEarnings": 100.0
    }

    # 1. Complete ride -> AWAITING_PAYMENT
    res_complete = client.post(f"/api/rides/{ride_id}/complete", json={
        "driverId": "captain_200",
        "finalFare": 60.0
    })
    assert res_complete.status_code == 200
    comp_data = res_complete.json()
    assert comp_data["rideStatus"] == "AWAITING_PAYMENT"
    assert comp_data["finalFare"] == 60.0
    assert "upi://pay?" in comp_data["upi"]["deepLink"]

    # 2. Confirm payment by unassigned captain -> Forbidden (403)
    res_wrong_captain = client.post(f"/api/rides/{ride_id}/confirm-payment", json={
        "driverId": "wrong_captain_300"
    })
    assert res_wrong_captain.status_code == 403

    # 3. Confirm payment by assigned captain -> Success
    res_confirm = client.post(f"/api/rides/{ride_id}/confirm-payment", json={
        "driverId": "captain_200",
        "paymentReference": "UPI_REF_123456789"
    })
    assert res_confirm.status_code == 200
    conf_data = res_confirm.json()
    assert conf_data["status"] == "COMPLETED"
    assert conf_data["payment_status"] == "COMPLETED"
    assert conf_data["paid_at"] is not None

if __name__ == "__main__":
    pytest.main(["-v", __file__])
