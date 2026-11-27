-- ============================================================================
-- Migration: Add Direct P2P UPI Payment Fields to drivers and rides tables
-- Payano Two-Wheeler Ride-Hailing Platform
-- ============================================================================

BEGIN;

-- 1. Add upi_id and upi_verified to drivers (captains) table
ALTER TABLE drivers 
    ADD COLUMN IF NOT EXISTS upi_id VARCHAR(256),
    ADD COLUMN IF NOT EXISTS upi_verified BOOLEAN DEFAULT FALSE NOT NULL;

-- Create index on drivers.upi_id for lookups
CREATE INDEX IF NOT EXISTS idx_drivers_upi_id ON drivers(upi_id);

-- Optional: Check constraint to validate Indian UPI ID format directly in PostgreSQL
ALTER TABLE drivers 
    DROP CONSTRAINT IF EXISTS chk_driver_upi_id_format;

ALTER TABLE drivers 
    ADD CONSTRAINT chk_driver_upi_id_format 
    CHECK (
        upi_id IS NULL OR (
            upi_id ~ '^[a-zA-Z0-9.\-_]{2,256}@[a-zA-Z]{2,64}$'
            AND LOWER(SPLIT_PART(upi_id, '@', 2)) NOT IN (
                'gmail.com', 'yahoo.com', 'hotmail.com', 'outlook.com', 
                'icloud.com', 'proton.me', 'zoho.com', 'live.com', 'aol.com'
            )
        )
    );

-- 2. Add payment_method, payment_status, and paid_at to rides table
ALTER TABLE rides 
    ADD COLUMN IF NOT EXISTS payment_method VARCHAR(32) DEFAULT 'UPI_P2P',
    ADD COLUMN IF NOT EXISTS payment_status VARCHAR(32) DEFAULT 'PENDING',
    ADD COLUMN IF NOT EXISTS paid_at TIMESTAMPTZ;

-- Create indices on rides payment_status and payment_method
CREATE INDEX IF NOT EXISTS idx_rides_payment_status ON rides(payment_status);
CREATE INDEX IF NOT EXISTS idx_rides_payment_method ON rides(payment_method);

COMMIT;
