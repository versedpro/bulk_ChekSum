WITH 
mayhem_mints AS (
    SELECT
        DISTINCT account_arguments[1] AS token
    FROM solana.instruction_calls
    WHERE 
        bytearray_substring(data, 1, 7) = 0xd6904cec5f8b31
        AND executing_account = '6EF8rrecthR5Dkzon8Nwu78hRvfCKubJ14M5uBEwF6P'
        AND outer_executing_account = '6EF8rrecthR5Dkzon8Nwu78hRvfCKubJ14M5uBEwF6P'
        AND cardinality(account_arguments) >= 10
        AND account_arguments[10] = 'MAyhSmzXzV1pTf7LsNkrNwkWKTo4ougAJ1PPg47MD4e'
        AND tx_success = true
        AND block_time >= NOW() - INTERVAL '15' DAY
        AND 
        (
            (
            bytearray_substring(data, bytearray_length(data) - 1, 1) != 0x00
            AND bytearray_substring(data, bytearray_length(data) - 1, 1) != 0x01
            AND bytearray_substring(data, bytearray_length(data), 1) = 0x01
            )
            OR bytearray_substring(data, bytearray_length(data) - 1, 1) = 0x01
        )
),
launchlab_mints AS (
    SELECT
        MIN(block_time) AS block_time,
        MIN(block_slot) AS block_slot,
        account_arguments[7] AS token,
        tx_signer AS dev
    FROM solana.instruction_calls
    WHERE block_time >= NOW() - INTERVAL '15' day
      AND executing_account = 'LanMV9sAd7wArD4vJFi2qDdfnVhFxYSUg6eADduJ3uj'
        AND (
      varbinary_starts_with(data, 0xafaf6d1f0d989bed)
      OR varbinary_starts_with(data, 0x4399af27)
      )
      AND tx_success = true
    GROUP BY tx_id,
        CASE
            WHEN account_arguments[4] IN (
                'FfYek5vEz23cMkWsdJwG2oa6EphsvXSHrGpdALN4g6W1',
                'BuM6KDpWiTcxvrpXywWFiw45R2RNH8WURdvqoTDV1BW4'
            )
            THEN 'LetsBonk'
            ELSE 'LaunchLabs'
        END,
        account_arguments[7],
        tx_signer
),
creators AS (
    SELECT 
        pec.mint AS token,
        pec.evt_block_time AS block_time,
        pec.evt_block_slot AS block_slot,
        pec.evt_tx_signer AS dev,
        CASE
            WHEN mm.token IS NOT NULL THEN 'pump-mayhem'
            ELSE 'pump'
        END AS project
    FROM pumpdotfun_solana.pump_evt_createevent pec
    LEFT JOIN mayhem_mints mm ON mm.token = pec.mint
    WHERE pec.evt_block_time >= NOW() - INTERVAL '15' day

    UNION ALL

    SELECT
        token,
        block_time,
        block_slot,
        dev,
        'launchlab' AS project
    FROM launchlab_mints

    UNION ALL

    SELECT
        mt.base_mint AS token,
        mt.evt_block_time AS block_time,
        mt.evt_block_slot AS block_slot,
        mt.evt_tx_signer AS dev,
        'meteora' AS project
    FROM meteora_solana.dynamic_bonding_curve_evt_evtinitializepool mt
    WHERE evt_block_time >= (NOW() - INTERVAL '15' day)
)

SELECT
  *
FROM creators