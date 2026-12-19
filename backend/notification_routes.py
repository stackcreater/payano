"""
FastAPI Firebase Cloud Messaging Notification Service

Provides FCM token registration, notification sending via Firebase Admin SDK,
and notification history persistence in the `notifications` Firestore collection.
"""

import logging
import os
import uuid
from datetime import datetime, timezone
from typing import Any, Dict, List, Optional

from fastapi import APIRouter, Body, HTTPException
from pydantic import BaseModel, Field

logger = logging.getLogger(__name__)

# ─── Router ───────────────────────────────────────────────────────────────

router = APIRouter(prefix="/api/notifications", tags=["Firebase Notifications"])
fcm_compat_router = APIRouter(tags=["Firebase Notifications"])


def _get_firestore_db():
    """Return the initialized Firestore client from main.py if available."""
    try:
        import main as backend_main
        return backend_main.db
    except Exception:
        return None


def _get_mem_db() -> Dict[str, Dict[str, Dict[str, Any]]]:
    try:
        import main as backend_main
        return backend_main._MEM_DB
    except Exception:
        return {}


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
    token: str = Field(..., min_length=10)
    userId: Optional[str] = None
    user_id: Optional[str] = None
    role: str = 'rider'

    @property
    def resolved_user_id(self) -> str:
        uid = (self.userId or self.user_id or '').strip()
        if not uid:
            raise ValueError('userId is required')
        return uid


class MultiTokenRequest(BaseModel):
    tokens: List[str]
    userId: Optional[str] = None
    user_id: Optional[str] = None
    role: str = 'rider'


class SendNotificationRequest(BaseModel):
    title: str
    body: str
    type: str = 'general'
    role: str = 'rider'
    user_ids: Optional[List[str]] = None
    userId: Optional[str] = None
    ride_id: Optional[str] = None
    data_payload: Optional[Dict[str, Any]] = None


# ─── Firestore Helpers ────────────────────────────────────────────────────

def _collections_for_role(role: str) -> List[str]:
    norm = (role or 'rider').strip().lower()
    if norm in ('driver', 'paakan', 'paagan'):
        return ['paakan']
    return ['payani']


# ─── FCM Token Management ──────────────────────────────────────────────────

async def save_fcm_token(token_data: Dict[str, str]) -> bool:
    try:
        token = (token_data.get('token') or '').strip()
        user_id = (token_data.get('user_id') or token_data.get('userId') or '').strip()
        role = (token_data.get('role') or 'rider').strip().lower()
        if not token or not user_id:
            return False

        now_iso = datetime.now(timezone.utc).isoformat()
        cols = _collections_for_role(role)
        mem = _get_mem_db()
        db = _get_firestore_db()

        for col in cols:
            mem.setdefault(col, {}).setdefault(user_id, {}).update({
                'fcmToken': token,
                'updatedAt': now_iso,
            })
            if db is not None:
                try:
                    user_ref = db.collection(col).document(user_id)
                    user_ref.set({'fcmToken': token, 'updatedAt': now_iso}, merge=True)
                    user_ref.collection('fcm_tokens').document(token).set({
                        'token': token,
                        'role': role,
                        'updatedAt': now_iso,
                    }, merge=True)
                except Exception as e:
                    logger.warning(f"Firestore token save warning ({col}/{user_id}): {e}")
        return True
    except Exception as e:
        logger.error(f"Error saving FCM token: {e}")
        return False


async def get_user_fcm_tokens(user_id: str, role: str) -> List[str]:
    tokens: List[str] = []
    db = _get_firestore_db()
    cols = _collections_for_role(role)

    if db is not None:
        for col in cols:
            try:
                user_ref = db.collection(col).document(user_id)
                snap = user_ref.get()
                if snap.exists:
                    data = snap.to_dict() or {}
                    t = data.get('fcmToken')
                    if t and t not in tokens:
                        tokens.append(t)
                for doc in user_ref.collection('fcm_tokens').stream():
                    d = doc.to_dict() or {}
                    t = d.get('token')
                    if t and t not in tokens:
                        tokens.append(t)
            except Exception as e:
                logger.warning(f"Error reading FCM tokens from {col}/{user_id}: {e}")

    mem = _get_mem_db()
    for col in cols:
        t = mem.get(col, {}).get(user_id, {}).get('fcmToken')
        if t and t not in tokens:
            tokens.append(t)

    return tokens


async def save_notification_record(
    user_id: str,
    title: str,
    body: str,
    notif_type: str = 'general',
    role: str = 'rider',
    data_payload: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    notif_id = f"notif_{uuid.uuid4().hex[:12]}"
    now_iso = datetime.now(timezone.utc).isoformat()
    record = {
        'id': notif_id,
        'userId': user_id,
        'role': role,
        'title': title,
        'body': body,
        'type': notif_type,
        'data': data_payload or {},
        'isRead': False,
        'createdAt': now_iso,
    }

    mem = _get_mem_db()
    mem.setdefault('notifications', {})[notif_id] = record

    db = _get_firestore_db()
    if db is not None:
        try:
            db.collection('notifications').document(notif_id).set(record)
        except Exception as e:
            logger.warning(f"Failed to persist notification in Firestore: {e}")

    return record


async def _send_single_token_notification(
    token: str,
    title: str,
    body: str,
    notif_type: str = 'general',
    data_payload: Optional[Dict[str, Any]] = None,
) -> Dict[str, Any]:
    try:
        from firebase_admin import messaging
        notification = messaging.Notification(title=title, body=body)
        data: Dict[str, str] = {'type': str(notif_type), 'title': str(title), 'body': str(body)}
        if data_payload:
            for k, v in data_payload.items():
                data[str(k)] = str(v)
        message = messaging.Message(notification=notification, token=token, data=data)
        response = messaging.send(message)
        return {'success': True, 'message_id': response}
    except Exception as e:
        logger.error(f"FCM error: {e}")
        if 'UNREGISTERED' in str(e) or 'INVALID_ARGUMENT' in str(e):
            return {'success': False, 'message': 'token_invalid', 'should_remove': True}
        return {'success': False, 'message': str(e)}


async def send_notification_to_user(
    user_id: str,
    title: str,
    body: str,
    type: str = 'general',
    data_payload: Optional[Dict[str, Any]] = None,
    role: str = 'rider',
) -> Dict[str, Any]:
    record = await save_notification_record(
        user_id=user_id,
        title=title,
        body=body,
        notif_type=type,
        role=role,
        data_payload=data_payload,
    )

    tokens = await get_user_fcm_tokens(user_id, role)
    if not tokens:
        return {
            'success': True,
            'saved': True,
            'notification': record,
            'message': 'Notification saved to history (no FCM token registered yet)',
        }

    results = []
    for token in tokens:
        results.append(await _send_single_token_notification(token, title, body, type, data_payload))

    return {
        'success': True,
        'saved': True,
        'fcmSent': any(r.get('success', False) for r in results),
        'notification': record,
        'results': results,
    }


# ─── Route Definitions ────────────────────────────────────────────────────

@fcm_compat_router.post("/api/fcm-token", status_code=200)
@router.post("/fcm-token", status_code=200)
async def register_fcm_token(token_req: FCMTokenRequest) -> Dict[str, str]:
    try:
        uid = token_req.resolved_user_id
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))

    success = await save_fcm_token({
        'token': token_req.token,
        'user_id': uid,
        'role': token_req.role,
    })
    if not success:
        raise HTTPException(status_code=400, detail="Failed to register FCM token")
    return {'status': 'success', 'message': 'FCM token registered successfully'}


@router.post("/fcm-tokens/multi", status_code=200)
async def multi_register_fcm_tokens(multi_req: MultiTokenRequest) -> Dict[str, str]:
    uid = (multi_req.userId or multi_req.user_id or '').strip()
    if not uid:
        raise HTTPException(status_code=400, detail="userId is required")
    for token in multi_req.tokens:
        await save_fcm_token({'token': token, 'user_id': uid, 'role': multi_req.role})
    return {'status': 'success', 'message': f'{len(multi_req.tokens)} FCM tokens registered'}


@router.post("/send", status_code=200)
async def send_notification_endpoint(req: SendNotificationRequest) -> Dict[str, Any]:
    targets = list(req.user_ids or [])
    if req.userId and req.userId not in targets:
        targets.append(req.userId)
    if not targets:
        raise HTTPException(status_code=400, detail="At least one userId or user_ids is required")

    payload = dict(req.data_payload or {})
    if req.ride_id:
        payload['rideId'] = req.ride_id

    results = []
    for uid in targets:
        results.append(await send_notification_to_user(
            user_id=uid,
            title=req.title,
            body=req.body,
            type=req.type,
            data_payload=payload,
            role=req.role,
        ))

    return {
        'status': 'success',
        'count': len(results),
        'results': results,
    }


@router.get("/{user_id}", status_code=200)
async def get_user_notifications(user_id: str) -> Dict[str, Any]:
    items: List[Dict[str, Any]] = []
    db = _get_firestore_db()
    if db is not None:
        try:
            docs = db.collection('notifications').where('userId', '==', user_id).stream()
            for doc in docs:
                d = doc.to_dict() or {}
                d['id'] = d.get('id') or doc.id
                items.append(d)
        except Exception as e:
            logger.warning(f"Firestore notifications read error: {e}")

    if not items:
        mem = _get_mem_db()
        items = [
            n for n in mem.get('notifications', {}).values()
            if n.get('userId') == user_id
        ]

    items.sort(key=lambda x: str(x.get('createdAt', '')), reverse=True)
    return {'status': 'success', 'notifications': items}


@router.patch("/{notification_id}/read", status_code=200)
async def mark_notification_read(notification_id: str) -> Dict[str, str]:
    mem = _get_mem_db()
    if notification_id in mem.get('notifications', {}):
        mem['notifications'][notification_id]['isRead'] = True

    db = _get_firestore_db()
    if db is not None:
        try:
            db.collection('notifications').document(notification_id).set({'isRead': True}, merge=True)
        except Exception as e:
            logger.warning(f"Firestore mark read warning: {e}")

    return {'status': 'success', 'message': 'Notification marked as read'}
