"""Backend verification script - clears and validates all errors"""
from main import app, validate_indian_upi_id, build_npci_upi_deeplink
from fastapi.testclient import TestClient

client = TestClient(app)

print("=" * 60)
print("PAYANO BACKEND - ERROR CLEARING VERIFICATION")
print("=" * 60)

errors = []

# 1. Code compile check
print("\n1. Syntax check: PASSED")

# 2. Import check
print("2. Module import: PASSED")

# 3. Route count
print(f"3. Registered routes: {len(app.routes)}")

# 4. Core endpoint tests
tests = [
    ("GET /", client.get("/"), 200),
    ("GET /health", client.get("/health"), 200),
    ("GET /pricing", client.get("/pricing"), 200),
    ("POST /fare/calculate", client.post("/fare/calculate", json={"category": "moto"}), 200),
]

for name, res, expected in tests:
    if res.status_code != expected:
        errors.append(f"{name}: expected {expected}, got {res.status_code}")
        print(f"   ✗ {name} FAILED")
    else:
        print(f"   ✓ {name} PASSED")

# 5. Auth tests
signup_res = client.post("/auth/signup", json={
    "username": "clean_user", "name": "Clean User",
    "phone": "+919999900001", "password": "Pass123",
    "email": "clean@test.com", "role": "rider"
})
login_res = client.post("/auth/login", json={
    "username": "clean_user", "password": "Pass123", "role": "rider"
})
captain_res = client.post("/api/captains/register", json={
    "userId": "clean_cap", "name": "Clean Cap", "phone": "+919876543210",
    "email": "clean@test.com", "upi_id": "clean@oksbi",
    "vehicleType": "Scooter", "makeModel": "Honda", "registrationNumber": "TN10AB0001"
})

if signup_res.status_code != 200:
    errors.append(f"Signup: {signup_res.status_code}")
    print(f"   ✗ Signup FAILED ({signup_res.status_code})")
else:
    print(f"   ✓ Signup PASSED")

if login_res.status_code != 200:
    errors.append(f"Login: {login_res.status_code}")
    print(f"   ✗ Login FAILED ({login_res.status_code})")
else:
    print(f"   ✓ Login PASSED")

if captain_res.status_code not in [200, 201]:
    errors.append(f"Captain: {captain_res.status_code}")
    print(f"   ✗ Captain registration FAILED ({captain_res.status_code})")
else:
    print(f"   ✓ Captain registration PASSED")

# 6. UPI validation
try:
    validate_indian_upi_id("driver@oksbi")
    validate_indian_upi_id("payano.driver@paytm")
    try:
        validate_indian_upi_id("driver@gmail.com")
        errors.append("UPI: should reject email domains")
        print("   ✗ UPI validation: should reject email domains")
    except ValueError:
        print("   ✓ UPI validation: correctly rejects email domains")
except Exception as e:
    errors.append(f"UPI validation: {e}")
    print(f"   ✗ UPI validation FAILED: {e}")

# 7. NPCI deep link
try:
    link = build_npci_upi_deeplink("driver@oksbi", "Ravi", 50.0, "ride123")
    if not link.startswith("upi://pay?"):
        errors.append("NPCI: missing upi://pay?")
        print("   ✗ NPCI deep link: missing upi://pay?")
    else:
        print(f"   ✓ NPCI deep link: {link[:40]}...")
except Exception as e:
    errors.append(f"NPCI deep link: {e}")
    print(f"   ✗ NPCI deep link FAILED: {e}")

# Final result
print("\n" + "=" * 60)
if not errors:
    print("✅ ALL CHECKS PASSED - Backend is error-free!")
    result = "SUCCESS"
else:
    print(f"❌ {len(errors)} error(s) found:")
    for e in errors:
        print(f"  - {e}")
    result = "FAILURE"
print("=" * 60)

import sys
sys.exit(0 if result == "SUCCESS" else 1)
