"""
FastAPI Firebase Cloud Messaging Notification Service

Provides reusable FCM notification functionality using Firebase Admin SDK.
Supports sending notifications for all app types (riders, drivers, admins).
Handles single user and multiple users, token validation, and error handling.
"""

import json
import logging
import os
from typing import List, Optional, Dict, Any, Union
from firebase_admin import firestore

from fastapi import APIRouter, Body, Depends, HTTPException, status
from pydantic import BaseModel, Field

# Load environment variables
from dotenv import load_dotenv

logger = logging.getLogger(__name__)

# ─── Firebase Admin SDK Initialization ─────────────────────────────────────

# Service account key path from environment variable
FCM_SERVICE_ACCOUNT_PATH = os.getenv(
    'FCM_SERVICE_ACCOUNT_PATH',
    os.path.join(os.path.dirname(__file__), '..', '..', '..', 'payano-49f04-firebase-adminsdk-fbsvc-c3c780bc8f.json')
)

_firebase_initialized = False


def init_firebase_admin():
    global _firebase_initialized
    if _firebase_initialized:
        return
    try:
        import firebase_admin
        from firebase_admin import credentials, firestore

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

# Firestore client (only if initialized)
_db = firestore.client() if _firebase_initialized else None

# ─── Router ───────────────────────────────────────────────────────────────

router = APIRouter(prefix="/api/notifications", tags=["Firebase Notifications"])

# ─── Notification Types ──────────────────────────────────────────────────

class NotificationType:
    profileCreated = 'profile_created'
    adminAccepted = 'admin_accepted'
    unauthorized = 'unauthorized'
    driverAssigned = 'driver_assigned'
    riderArrived = 'rider_arrived'
    searchRelated = 'search_related'


# ─── Pydantic Models ──────────────────────────────────────────────────────

class FCMTokenRequest(BaseModel):
    token: str
    user_id: str
    role: str = 'rider'

    @classmethod
    def validate_token(cls, v: str) -> str:
        if not v or len(v) < 20:
            raise ValueError('Invalid FCM token format')
        return v


class MultiTokenRequest(BaseModel):
    tokens: List[str]
    user_id: str
    role: str = 'rider'


class SendNotificationRequest(BaseModel):
    title: str
    body: str
    type: str = 'general'
    user_ids: Optional[List[str]] = None
    ride_id: Optional[str] = None
    data_payload: Optional[Dict[str, Any]] = None


# ─── Firestore Helpers ────────────────────────────────────────────────────

def _get_user_collection(role: str) -> str:
    return 'drivers' if role == 'driver' else 'users'


def _get_fcm_tokens_collection(role: str) -> str:
    return f'{_get_user_collection(role)}/fcm_tokens'


def _get_user_fcm_token_ref(role: str, user_id: str):
    if _firebase_initialized and _db is not None:
        return _db.collection(_get_user_collection(role)).document(user_id).collection('fcm_tokens')
    return None


# ─── FCM Token Management ──────────────────────────────────────────────────

async def save_fcm_token(token_data: Dict[str, str]) -> bool:
    try:
        token = token_data.get('token', '')
        user_id = token_data.get('user_id', '')
        role = token_data.get('role', 'rider')
        if not token or not user_id:
            return False
        if _firebase_initialized and _db is not None:
            token_ref = _get_fcm_tokens_collection(role, user_id).document(token)
            await token_ref.set({
                'token': token,
                'createdAt': firestore.SERVER_TIMESTAMP,
                'updatedAt': firestore.SERVER_TIMESTAMP,
            }, merge=True)
        return True
    except Exception as e:
        logger.error(f"Error saving FCM token: {e}")
        return False


async def remove_fcm_token(token: str, user_id: str, role: str) -> bool:
    try:
        if _firebase_initialized and _db is not None:
            token_ref = _get_fcm_tokens_collection(role, user_id).document(token)
            await token_ref.delete()
        return True
    except Exception as e:
        logger.error(f"Error removing FCM token: {e}")
        return False


async def get_user_fcm_tokens(user_id: str, role: str) -> List[str]:
    try:
        if _firebase_initialized and _db is not None:
            token_collection = _get_fcm_tokens_collection(role, user_id)
            docs = await token_collection.stream()
            tokens = []
            for doc in docs:
                data = doc.to_dict()
                if data and 'token' in data:
                    tokens.append(data['token'])
            return tokens
    except Exception as e:
        logger.error(f"Error getting FCM tokens: {e}")
        return []


async def remove_all_user_tokens(user_id: str, role: str) -> bool:
    try:
        if _firebase_initialized and _db is not None:
            token_collection = _get_fcm_tokens_collection(role, user_id)
            docs = await token_collection.stream()
            batch = db.batch()
            for doc in docs:
                batch.delete(doc.reference)
            await batch.commit()
        return True
    except Exception as e:
        logger.error(f"Error removing all tokens: {e}")
        return False


# ─── Notification Building ─────────────────────────────────────────────────

def build_notification_payload(title: str, body: str, type: str = 'general',
                                ride_id: Optional[str] = None,
                                driver_id: Optional[str] = None,
                                user_id: Optional[str] = None,
                                extra_data: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
    data = {'type': type, 'title': title, 'body': body}
    if ride_id: data['rideId'] = ride_id
    if driver_id: data['driverId'] = driver_id
    if user_id: data['userId'] = user_id
    if extra_data: data.update(extra_data)
    return data


# ─── Send Notification to Single User ──────────────────────────────────────

async def send_notification_to_user(user_id: str, title: str, body: str,
                                     type: str = 'general',
                                     data_payload: Optional[Dict[str, Any]] = None,
                                     role: str = 'rider') -> Dict[str, Any]:
    try:
        if not _firebase_initialized:
            return {'success': False, 'message': 'Firebase not initialized'}
        tokens = await get_user_fcm_tokens(user_id, role)
        if not tokens:
            return {'success': False, 'message': 'No FCM tokens registered'}
        if len(tokens) == 1:
            return await _send_single_token_notification(tokens[0], title, body, type, data_payload)
        else:
            results = []
            for token in tokens:
                result = await _send_single_token_notification(token, title, body, type, data_payload)
                results.append(result)
            return {
                'success': any(r.get('success', False) for r in results),
                'message': f'Sent to {sum(1 for r in results if r.get("success"))} of {len(tokens)} tokens',
                'results': results,
            }
    except Exception as e:
        logger.error(f"Error sending notification: {e}")
        return {'success': False, 'message': str(e)}


async def _send_single_token_notification(token: str, title: str, body: str,
                                           type: str = 'general',
                                           data_payload: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
    try:
        from firebase_admin import messaging
        notification = messaging.Notification(title=title, body=body)
        data = {'type': type, 'title': title, 'body': body}
        if data_payload:
            data.update(data_payload)
        message = messaging.Message(notification=notification, token=token, data=data)
        response = messaging.send(message)
        return {'success': True, 'message_id': response}
    except Exception as e:
        logger.error(f"FCM error: {e}")
        if 'UNREGISTERED' in str(e) or 'INVALID_ARGUMENT' in str(e):
            return {'success': False, 'message': 'token_invalid', 'should_remove': True}
        return {'success': False, 'message': str(e)}


# ─── Send Notification to Multiple Users ───────────────────────────────────

async def send_notification_to_multi_user(title: str, body: str, type: str = 'general',
                                          user_ids: Optional[List[str]] = None,
                                          data_payload: Optional[Dict[str, Any]] = None,
                                          role: str = 'rider') -> Dict[str, Any]:
    try:
        if not _firebase_initialized:
            return {'success': False, 'message': 'Firebase not initialized'}
        if user_ids:
            results = []
            for user_id in user_ids:
                result = await send_notification_to_user(user_id, title, body, type, data_payload, role)
                results.append(result)
            return {'success': any(r.get('success', False) for r in results),
                    'message': f'Processed {len(results)} users',
                    'results': results}
        return {'success': False, 'message': 'user_ids required'}
    except Exception as e:
        logger.error(f"Error sending multi-user notification: {e}")
        return {'success': False, 'message': str(e)}


# ─── Type-Specific Notification Functions ──────────────────────────────────

async def send_profile_created_notification(user_id: str, role: str = 'rider') -> Dict[str, Any]:
    return await send_notification_to_user(user_id,
        'Your profile has been created successfully',
        'Your profile has been created successfully. You can now set up your account.',
        type=NotificationType.profileCreated, role=role)


async def send_admin_accepted_notification(user_id: str, role: str = 'rider') -> Dict[str, Any]:
    return await send_notification_to_user(user_id,
        'Your account has been approved. You can now take rides',
        'Your account has been approved. You can now take rides and accept trip requests.',
        type=NotificationType.adminAccepted, role=role)


async def send_unauthorized_status_notification(user_id: str, role: str = 'rider') -> Dict[str, Any]:
    return await send_notification_to_user(user_id,
        'Account Status',
        'Your account is not yet approved. Please wait for admin approval.',
        type=NotificationType.unauthorized, role=role)


async def send_driver_assigned_notification(user_id: str, driver_name: str, ride_id: str, role: str = 'rider') -> Dict[str, Any]:
    return await send_notification_to_user(user_id,
        'Driver Assigned',
        f'Driver {driver_name} has been assigned to your ride',
        type=NotificationType.driverAssigned,
        data_payload={'rideId': ride_id, 'driverName': driver_name},
        role=role)


async def send_rider_arrived_notification(user_id: str, location: str, role: str = 'rider') -> Dict[str, Any]:
    return await send_notification_to_user(user_id,
        'Rider Arrived',
        f'You have reached the location: {location}',
        type=NotificationType.riderArrived,
        data_payload={'location': location},
        role=role)


async def send_search_related_notification(user_id: str, title: str, body: str, role: str = 'rider',
                                          extra_data: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
    final_data = extra_data or {}
    return await send_notification_to_user(user_id, title, body,
        type=NotificationType.searchRelated, role=role,
        data_payload=final_data)


# ─── FCM Token Endpoints ───────────────────────────────────────────────────

async def register_fcm_token_endpoint(token_request: FCMTokenRequest) -> Dict[str, str]:
    success = await save_fcm_token({'token': token_request.token,
                                    'user_id': token_request.user_id,
                                    'role': token_request.role})
    return {'status': 'success', 'message': 'FCM token registered successfully'} if success else {'status': 'error', 'message': 'Failed'}


async def multi_register_fcm_tokens_endpoint(multi_request: MultiTokenRequest) -> Dict[str, str]:
    try:
        for token in multi_request.tokens:
            await save_fcm_token({'token': token,
                                'user_id': multi_request.user_id,
                                'role': multi_request.role})
        return {'status': 'success', 'message': f'{len(multi_request.tokens)} FCM tokens registered'}
    except Exception as e:
        logger.error(f"Error: {e}")
        return {'status': 'error', 'message': str(e)}


# ─── Route Definitions ────────────────────────────────────────────────────

@router.post("/fcm-token", status_code=200)
async def register_fcm_token(token_req: FCMTokenRequest) -> Dict[str, str]:
    return await register_fcm_token_endpoint(token_req)


@router.post("/fcm-tokens/multi", status_code=200)
async def multi_register_fcm_tokens(multi_req: MultiTokenRequest) -> Dict[str, str]:
    return await multi_register_fcm_tokens_endpoint(multi_req)


@router.post("/profile-created")
async def notify_profile_created(current_user: dict = Depends(
    lambda: None)) -> Dict[str, Any]:
    # Dependency injection would use get_current_user from auth module
    # For now, this is a placeholder
    return {"status": "placeholder", "message": "Use get_current_user from auth"}


@router.post("/admin-accepted")
async def notify_admin_accepted(current_user: dict = Depends(
    lambda: None)) -> Dict[str, Any]:
    return {"status": "placeholder", "message": "Use get_current_user from auth"}


@router.post("/unauthorized-status")
async def notify_unauthorized_status(current_user: dict = Depends(
    lambda: None)) -> Dict[str, Any]:
    return {"status": "placeholder", "message": "Use get_current_user from auth"}


@router.post("/driver-assigned")
async def notify_driver_assigned(ride_id: str = Body(...),
                                 driver_name: str = Body(...),
                                 current_user: dict = Depends(
                                     lambda: None)) -> Dict[str, Any]:
    return {"status": "placeholder", "message": "Use get_current_user from auth"}


@router.post("/rider-arrived")
async def notify_rider_arrived(location: str = Body(...),
                               current_user: dict = Depends(
                                   lambda: None)) -> Dict[str, Any]:
    return {"status": "placeholder", "message": "Use get_current_user from auth"}


@router.post("/search-related")
async def notify_search_related(title: str = Body(...),
                                body: str = Body(...),
                                current_user: dict = Depends(
                                    lambda: None)) -> Dict[str, Any]:
    return {"status": "placeholder", "message": "Use get_current_user from auth"}