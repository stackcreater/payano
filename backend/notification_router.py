"""
FastAPI Firebase Cloud Messaging Notification Service

Provides reusable FCM notification functionality using Firebase Admin SDK.
Supports sending notifications for all app types (riders, drivers, admins).
Handles single user and multiple users, token validation, and error handling.
"""

import logging
import os
from typing import List, Optional, Dict, Any

import firebase_admin
from firebase_admin import credentials, messaging, firestore
from pydantic import BaseModel, field_validator
from fastapi import HTTPException, status

# Load environment variables
from dotenv import load_dotenv

# Try to load .env from backend directory
dotenv_path = os.path.join(os.path.dirname(__file__), '.env')
if os.path.exists(dotenv_path):
    load_dotenv(dotenv_path)

logger = logging.getLogger(__name__)

# ─── Firebase Admin SDK Initialization ─────────────────────────────────────

# Service account key path from environment variable
FCM_SERVICE_ACCOUNT_PATH = os.getenv(
    'FCM_SERVICE_ACCOUNT_PATH',
    os.path.join(os.path.dirname(__file__), '..', '..', '..', 'payano-49f04-firebase-adminsdk-fbsvc-c3c780bc8f.json')
)

# Initialize Firebase Admin only once
_firebase_initialized = False


def init_firebase_admin():
    """Initialize Firebase Admin SDK with service account."""
    global _firebase_initialized

    if _firebase_initialized or firebase_admin._apps:
        _firebase_initialized = True
        return

    try:
        # Check if service account file exists
        if os.path.exists(FCM_SERVICE_ACCOUNT_PATH):
            cred = credentials.Certificate(FCM_SERVICE_ACCOUNT_PATH)
            firebase_admin.initialize_app(cred)
            logger.info(f"Firebase Admin initialized with service account: {FCM_SERVICE_ACCOUNT_PATH}")
        else:
            # Try to find the key in common locations
            possible_paths = [
                os.path.join(os.path.dirname(__file__), 'payano-49f04-firebase-adminsdk-fbsvc-c3c780bc8f.json'),
                os.path.join(os.path.dirname(__file__), 'payano-49f04-firebase-adminsdk-fbsvc-258a9a33a1.json'),
                os.path.join(os.path.dirname(__file__), '..', 'payano-49f04-firebase-adminsdk-fbsvc-c3c780bc8f.json'),
                os.path.join(os.path.dirname(__file__), '..', 'payano-49f04-firebase-adminsdk-fbsvc-258a9a33a1.json'),
            ]

            found_path = None
            for path in possible_paths:
                if os.path.exists(path):
                    found_path = path
                    break

            if found_path:
                cred = credentials.Certificate(found_path)
                firebase_admin.initialize_app(cred)
                logger.info(f"Firebase Admin initialized with service account: {found_path}")
            else:
                # Try default credentials (e.g., in Cloud Run/Cloud Functions)
                firebase_admin.initialize_app()
                logger.warning("Firebase Admin initialized with default credentials")

        _firebase_initialized = True
    except Exception as e:
        logger.error(f"Failed to initialize Firebase Admin: {e}")
        # Don't raise - allow app to run in degraded mode
        _firebase_initialized = False


init_firebase_admin()

# Firestore client
try:
    _db = firestore.client() if _firebase_initialized else None
except Exception as e:
    logger.warning(f"Firestore client unavailable in current environment: {e}")
    _db = None


# ─── Notification Types ──────────────────────────────────────────────────

class NotificationType:
    """Enum-like class for notification types."""
    profileCreated = 'profile_created'
    adminAccepted = 'admin_accepted'
    unauthorized = 'unauthorized'
    driverAssigned = 'driver_assigned'
    riderArrived = 'rider_arrived'
    searchRelated = 'search_related'


# ─── Pydantic Models for API Requests ──────────────────────────────────────

class FCMTokenRequest(BaseModel):
    """Request model for FCM token registration."""
    token: str
    user_id: str
    role: str = 'rider'  # rider or driver

    @field_validator('token')
    @classmethod
    def validate_token(cls, v: str) -> str:
        if not v or len(v) < 20:
            raise ValueError('Invalid FCM token format')
        return v


class MultiTokenRequest(BaseModel):
    """Request model for registering multiple FCM tokens (e.g., multiple devices)."""
    tokens: List[str]
    user_id: str
    role: str = 'rider'


class SendNotificationRequest(BaseModel):
    """Request model for sending a notification."""
    title: str
    body: str
    type: str = 'general'
    user_ids: Optional[List[str]] = None  # None means send to all/filtered
    ride_id: Optional[str] = None
    data_payload: Optional[Dict[str, Any]] = None


# ─── Firestore Helpers ────────────────────────────────────────────────────

def _get_user_collection(role: str) -> str:
    """Get the Firestore collection name based on user role."""
    return 'paakan' if role == 'driver' else 'payani'


def _get_user_fcm_token_ref(role: str, user_id: str) -> Optional[firestore.CollectionReference]:
    """Get a reference to a user's FCM tokens subcollection."""
    if _db is None:
        return None
    return _db.collection(_get_user_collection(role)).document(user_id).collection('fcm_tokens')


# ─── FCM Token Management ──────────────────────────────────────────────────

async def save_fcm_token(token_data: Dict[str, str]) -> bool:
    """
    Save or update an FCM token for a user.
    """
    if _db is None:
        return False
    try:
        token = token_data.get('token', '')
        user_id = token_data.get('user_id', '')
        role = token_data.get('role', 'rider')

        if not token or not user_id:
            logger.error("Missing token or user_id in save_fcm_token")
            return False

        # Store in the appropriate collection based on role
        token_ref = (
            _db.collection(_get_user_collection(role))
            .document(user_id)
            .collection('fcm_tokens')
            .document(token)
        )
        token_ref.set({
            'token': token,
            'createdAt': firestore.SERVER_TIMESTAMP,
            'updatedAt': firestore.SERVER_TIMESTAMP,
        }, merge=True)

        logger.debug(f"FCM token saved for user: {user_id}, role: {role}")
        return True

    except Exception as e:
        logger.error(f"Error saving FCM token: {e}")
        return False


async def remove_fcm_token(token: str, user_id: str, role: str) -> bool:
    """
    Remove an FCM token from the database.
    """
    if _db is None:
        return False
    try:
        # Remove from the user's FCM tokens subcollection
        token_ref = (
            _db.collection(_get_user_collection(role))
            .document(user_id)
            .collection('fcm_tokens')
            .document(token)
        )
        token_ref.delete()

        # Also try to remove from the main user/driver document
        user_collection = _get_user_collection(role)
        user_doc = _db.collection(user_collection).document(user_id)
        user_doc.update({
            'fcmToken': firestore.DELETE_FIELD,
        })

        logger.debug(f"FCM token removed: {token[:20]}... for user: {user_id}")
        return True

    except Exception as e:
        logger.error(f"Error removing FCM token: {e}")
        return False


async def get_user_fcm_tokens(user_id: str, role: str) -> List[str]:
    """
    Get all FCM tokens for a specific user.
    """
    if _db is None:
        return []
    try:
        token_collection = (
            _db.collection(_get_user_collection(role))
            .document(user_id)
            .collection('fcm_tokens')
        )
        docs = token_collection.stream()
        tokens = []
        for doc in docs:
            data = doc.to_dict()
            if data and 'token' in data:
                tokens.append(data['token'])
        return tokens
    except Exception as e:
        logger.error(f"Error getting FCM tokens for user {user_id}: {e}")
        return []


async def remove_all_user_tokens(user_id: str, role: str) -> bool:
    """
    Remove all FCM tokens for a user.
    """
    if _db is None:
        return False
    try:
        token_collection = (
            _db.collection(_get_user_collection(role))
            .document(user_id)
            .collection('fcm_tokens')
        )
        docs = token_collection.stream()
        batch = _db.batch()
        for doc in docs:
            batch.delete(doc.reference)
        batch.commit()
        logger.info(f"All FCM tokens removed for user: {user_id}")
        return True
    except Exception as e:
        logger.error(f"Error removing all FCM tokens for user {user_id}: {e}")
        return False


# ─── Notification Building ─────────────────────────────────────────────────

def build_notification_payload(
    title: str,
    body: str,
    type: str = 'general',
    ride_id: Optional[str] = None,
    driver_id: Optional[str] = None,
    user_id: Optional[str] = None,
    extra_data: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    """
    Build a notification payload suitable for FCM.
    """
    data: Dict[str, Any] = {
        'type': type,
        'title': title,
        'body': body,
    }

    if ride_id:
        data['rideId'] = ride_id
    if driver_id:
        data['driverId'] = driver_id
    if user_id:
        data['userId'] = user_id

    if extra_data:
        data.update(extra_data)

    return data


def build_apns_payload(
    title: str,
    body: str,
    type: str = 'general',
    **kwargs,
) -> Dict[str, Any]:
    """
    Build APNs (iOS) payload.
    """
    aps: Dict[str, Any] = {
        'alert': {
            'title': title,
            'body': body,
        },
        'sound': 'default',
    }

    if type:
        aps['type'] = type

    return {'aps': aps, 'data': kwargs}


# ─── Send Notification to Single User ──────────────────────────────────────

async def send_notification_to_user(
    user_id: str,
    title: str,
    body: str,
    type: str = 'general',
    data_payload: Optional[Dict[str, Any]] = None,
    role: str = 'rider',
) -> Dict[str, Any]:
    """
    Send a notification to a single user.
    """
    try:
        if not _firebase_initialized:
            logger.warning("Firebase not initialized, skipping notification")
            return {'success': False, 'message': 'Firebase not initialized'}

        # Get the user's FCM tokens
        tokens = await get_user_fcm_tokens(user_id, role)

        if not tokens:
            logger.warning(f"No FCM tokens found for user: {user_id}")
            return {'success': False, 'message': 'No FCM tokens registered'}

        # If user has only one token, send directly; otherwise use multicast
        if len(tokens) == 1:
            return await _send_single_token_notification(
                tokens[0], title, body, type, data_payload
            )
        else:
            # Multiple tokens - send to each individually
            results = []
            for token in tokens:
                result = await _send_single_token_notification(
                    token, title, body, type, data_payload
                )
                results.append(result)
            return {
                'success': any(r.get('success', False) for r in results),
                'message': f'Sent to {sum(1 for r in results if r.get("success"))} of {len(tokens)} tokens',
                'results': results,
            }

    except Exception as e:
        logger.error(f"Error sending notification to user {user_id}: {e}")
        return {'success': False, 'message': str(e)}


async def _send_single_token_notification(
    token: str,
    title: str,
    body: str,
    type: str = 'general',
    data_payload: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    """
    Send a notification to a single FCM token.
    """
    try:
        # Build the notification payload
        notification = messaging.Notification(
            title=title,
            body=body,
        )

        # Build data payload
        data: Dict[str, str] = {
            'type': type,
            'title': title,
            'body': body,
        }
        if data_payload:
            data.update({str(k): str(v) for k, v in data_payload.items() if v is not None})

        # Create the message
        message = messaging.Message(
            notification=notification,
            token=token,
            data=data,
        )

        # Send the message
        response = messaging.send(message)

        logger.info(f"Successfully sent notification to token: {token[:20]}...")
        return {
            'success': True,
            'message_id': response,
        }

    except Exception as e:
        logger.error(f"FCM messaging error: {e}")
        # Handle specific error codes
        if 'UNREGISTERED' in str(e) or 'INVALID_ARGUMENT' in str(e):
            # Token is invalid/expired - remove from DB
            return {'success': False, 'message': 'token_invalid', 'should_remove': True}
        return {'success': False, 'message': str(e)}


# ─── Send Notification to Multiple Users ───────────────────────────────────

async def send_notification_to_multi_user(
    title: str,
    body: str,
    type: str = 'general',
    user_ids: Optional[List[str]] = None,
    data_payload: Optional[Dict[str, Any]] = None,
    role: str = 'rider',
) -> Dict[str, Any]:
    """
    Send a notification to multiple users.
    """
    try:
        if not _firebase_initialized:
            logger.warning("Firebase not initialized, skipping notification")
            return {'success': False, 'message': 'Firebase not initialized'}

        if user_ids:
            # Send to specific users
            results = []
            for user_id in user_ids:
                result = await send_notification_to_user(
                    user_id, title, body, type, data_payload, role
                )
                results.append(result)
            return {
                'success': any(r.get('success', False) for r in results),
                'message': f'Processed {len(results)} users',
                'results': results,
            }
        else:
            # This would require a topic or a query to get all users
            # For now, return an error indicating need for user_ids
            return {
                'success': False,
                'message': 'user_ids required for multi-user notification',
            }

    except Exception as e:
        logger.error(f"Error sending multi-user notification: {e}")
        return {'success': False, 'message': str(e)}


# ─── Type-Specific Notification Functions ──────────────────────────────────

async def send_profile_created_notification(user_id: str, role: str = 'rider') -> Dict[str, Any]:
    """
    Send 'Profile Created' notification.
    """
    return await send_notification_to_user(
        user_id=user_id,
        title='Your profile has been created successfully',
        body='Your profile has been created successfully. You can now set up your account.',
        type=NotificationType.profileCreated,
        role=role,
    )


async def send_admin_accepted_notification(user_id: str, role: str = 'rider') -> Dict[str, Any]:
    """
    Send 'Admin Accepted' notification - when admin accepts documents.
    """
    return await send_notification_to_user(
        user_id=user_id,
        title='Your account has been approved. You can now take rides',
        body='Your account has been approved. You can now take rides and accept trip requests.',
        type=NotificationType.adminAccepted,
        role=role,
    )


async def send_unauthorized_status_notification(user_id: str, role: str = 'rider') -> Dict[str, Any]:
    """
    Send 'Unauthorized Status' notification.
    """
    return await send_notification_to_user(
        user_id=user_id,
        title='Account Status',
        body='Your account is not yet approved. Please wait for admin approval.',
        type=NotificationType.unauthorized,
        role=role,
    )


async def send_driver_assigned_notification(
    user_id: str,
    driver_name: str,
    ride_id: str,
    role: str = 'rider',
) -> Dict[str, Any]:
    """
    Send 'Driver Assigned' notification.
    """
    return await send_notification_to_user(
        user_id=user_id,
        title='Driver Assigned',
        body=f'Driver {driver_name} has been assigned to your ride',
        type=NotificationType.driverAssigned,
        data_payload={
            'rideId': ride_id,
            'driverName': driver_name,
        },
        role=role,
    )


async def send_rider_arrived_notification(
    user_id: str,
    location: str,
    role: str = 'rider',
) -> Dict[str, Any]:
    """
    Send 'Rider Arrived' notification.
    """
    body_text = f'You have reached the location: {location}'
    return await send_notification_to_user(
        user_id=user_id,
        title='Rider Arrived',
        body=body_text,
        type=NotificationType.riderArrived,
        data_payload={'location': location},
        role=role,
    )


async def send_search_related_notification(
    user_id: str,
    title: str,
    body: str,
    role: str = 'rider',
    extra_data: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    """
    Send a search-related custom notification.
    """
    final_data = extra_data or {}
    return await send_notification_to_user(
        user_id=user_id,
        title=title,
        body=body,
        type=NotificationType.searchRelated,
        data_payload=final_data,
        role=role,
    )


# ─── FCM Token Endpoints ───────────────────────────────────────────────────

async def register_fcm_token_endpoint(
    token_request: FCMTokenRequest,
) -> Dict[str, str]:
    """
    Endpoint to register/update FCM token for a user.
    """
    success = await save_fcm_token({
        'token': token_request.token,
        'user_id': token_request.user_id,
        'role': token_request.role,
    })

    if success:
        return {'status': 'success', 'message': 'FCM token registered successfully'}
    else:
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail='Failed to register FCM token',
        )


async def multi_register_fcm_tokens_endpoint(
    multi_request: MultiTokenRequest,
) -> Dict[str, str]:
    """
    Endpoint to register multiple FCM tokens (for multiple devices).
    """
    try:
        # Store each token
        for token in multi_request.tokens:
            await save_fcm_token({
                'token': token,
                'user_id': multi_request.user_id,
                'role': multi_request.role,
            })

        return {'status': 'success', 'message': f'{len(multi_request.tokens)} FCM tokens registered'}
    except Exception as e:
        logger.error(f"Error registering multiple FCM tokens: {e}")
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail=str(e),
        )


# ─── FastAPI Route Definitions ────────────────────────────────────────────

# These routes would be included in your main FastAPI app:
#
# @app.post('/api/fcm-token')
# async def register_fcm_token(token_req: FCMTokenRequest):
#     return await register_fcm_token_endpoint(token_req)
#
# @app.post('/api/fcm-tokens/multi')
# async def multi_register_fcm_tokens(multi_req: MultiTokenRequest):
#     return await multi_register_fcm_tokens_endpoint(multi_req)
#
# @app.post('/api/notify/profile-created')
# async def notify_profile_created(current_user: dict = Depends(get_current_user)):
#     return await send_profile_created_notification(current_user['uid'])
#
# @app.post('/api/notify/admin-accepted')
# async def notify_admin_accepted(current_user: dict = Depends(get_current_user)):
#     return await send_admin_accepted_notification(current_user['uid'])
#
# @app.post('/api/notify/driver-assigned')
# async def notify_driver_assigned(
#     ride_id: str,
#     driver_name: str,
#     current_user: dict = Depends(get_current_user),
# ):
#     return await send_driver_assigned_notification(current_user['uid'], driver_name, ride_id)
#
# @app.post('/api/notify/rider-arrived')
# async def notify_rider_arrived(
#     location: str,
#     current_user: dict = Depends(get_current_user),
# ):
#     return await send_rider_arrived_notification(current_user['uid'], location)
#
# @app.post('/api/notify/search-related')
# async def notify_search_related(
#     title: str,
#     body: str,
#     current_user: dict = Depends(get_current_user),
#     extra_data: str = Body(...),
# ):
#     extra = json.loads(extra_data) if extra_data else {}
#     return await send_search_related_notification(current_user['uid'], title, body, extra_data=extra)