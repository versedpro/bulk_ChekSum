-- wallet_all_trades.sql + roundtrip filter + sane market_cap_at_trade
-- Also joins earliest on-chain token creation (creator + time) to measure sniping vs chase:
--   token_creator, token_created_at, token_create_source, seconds_from_create_to_first_buy
--
-- Creator coverage: pump.fun CreateEvent, Raydium LaunchLab mint instructions, Meteora pool init.
-- Tune creator_lookback (default 3y before start_date) if older tokens show NULL metadata.

WITH
constants AS (
    SELECT
        'YOUR_WALLET_ADDRESS_HERE' AS target_wallet,
        TIMESTAMP '2026-03-21' AS start_date,
        TIMESTAMP '2026-12-31' AS end_date,
        INTERVAL '30' DAY AS creator_lookback  -- 3 years before start_date; widen if needed
),
base_trades AS (
    SELECT
        block_time,
        block_slot,
        tx_index,
        trader_id AS wallet,
        CASE
            WHEN token_bought_mint_address = 'So11111111111111111111111111111111111111112' THEN token_sold_mint_address
            ELSE token_bought_mint_address
        END AS token_mint,
        CASE
            WHEN token_bought_mint_address = 'So11111111111111111111111111111111111111112' THEN 'sell'
            ELSE 'buy'
        END AS trade_type,
        CASE
            WHEN token_bought_mint_address = 'So11111111111111111111111111111111111111112' THEN token_bought_amount
            ELSE token_sold_amount
        END AS sol_amount,
        CASE
            WHEN token_bought_mint_address = 'So11111111111111111111111111111111111111112' THEN token_sold_amount
            ELSE token_bought_amount
        END AS token_amount,
        amount_usd,
        CASE
            WHEN project = 'pumpdotfun' THEN 'pump'
            WHEN project = 'pumpswap' THEN 'pump-mig'
            WHEN project = 'raydium_launchlab' THEN 'launchlab'
            WHEN project = 'raydium' THEN 'launchlab-mig'
            WHEN project = 'meteora' AND version = 3 THEN 'meteora-mig'
            WHEN project = 'meteora' AND version = 4 THEN 'meteoradbc'
            ELSE project
        END AS project,
        CAST(
            amount_usd * pow(10, 6) / NULLIF(
                CASE
                    WHEN token_bought_mint_address = 'So11111111111111111111111111111111111111112' THEN token_sold_amount
                    ELSE token_bought_amount
                END,
                0
            ) AS DOUBLE
        ) AS market_cap_at_trade_raw,
        token_bought_mint_address,
        token_sold_mint_address,
        tx_id
    FROM
        dex_solana.trades t
    WHERE
        trader_id = (SELECT target_wallet FROM constants)
        AND block_time >= (SELECT start_date FROM constants)
        AND block_time <= (SELECT end_date FROM constants)
        AND token_bought_mint_address != 'Es9vMFrzaCERmJfrF4H2FYD4KCoNkY11McCe8BenwNYB'
        AND token_sold_mint_address != 'EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v'
        AND (
            t.project = 'pumpdotfun'
            OR t.project = 'pumpswap'
            OR t.project = 'raydium_launchlab'
            OR t.project = 'raydium'
            OR t.project = 'meteora'
        )
),
tokens_with_inrange_buy AS (
    SELECT DISTINCT
        token_mint
    FROM
        base_trades
    WHERE
        trade_type = 'buy'
),
trades AS (
    SELECT
        b.*
    FROM
        base_trades AS b
    INNER JOIN tokens_with_inrange_buy AS q
        ON b.token_mint = q.token_mint
),
first_buy_per_token AS (
    SELECT
        token_mint,
        MIN(block_time) AS first_buy_block_time
    FROM
        trades
    WHERE
        trade_type = 'buy'
    GROUP BY
        1
),

-- pump.fun: first create per mint
pump_creates_numbered AS (
    SELECT
        mint AS token,
        evt_block_time AS token_created_at,
        evt_tx_signer AS token_creator,
        ROW_NUMBER() OVER (
            PARTITION BY mint
            ORDER BY evt_block_time ASC, evt_block_slot ASC
        ) AS rn
    FROM
        pumpdotfun_solana.pump_evt_createevent
    WHERE
        evt_block_time <= (SELECT end_date FROM constants)
        AND evt_block_time >= (SELECT start_date FROM constants) - (SELECT creator_lookback FROM constants)
),
pump_first AS (
    SELECT
        token,
        token_created_at,
        token_creator,
        'pump' AS token_create_source
    FROM
        pump_creates_numbered
    WHERE
        rn = 1
),

-- LaunchLab: one row per tx, then first appearance per token (see sol_creator.sql)
launchlab_per_tx AS (
    SELECT
        MIN(block_time) AS block_time,
        account_arguments[7] AS token,
        tx_signer AS dev
    FROM
        solana.instruction_calls
    WHERE
        block_time <= (SELECT end_date FROM constants)
        AND block_time >= (SELECT start_date FROM constants) - (SELECT creator_lookback FROM constants)
        AND executing_account = 'LanMV9sAd7wArD4vJFi2qDdfnVhFxYSUg6eADduJ3uj'
        AND (
            varbinary_starts_with(data, 0xafaf6d1f0d989bed)
            OR varbinary_starts_with(data, 0x4399af27)
        )
        AND tx_success = true
    GROUP BY
        tx_id,
        CASE
            WHEN account_arguments[4] IN (
                'FfYek5vEz23cMkWsdJwG2oa6EphsvXSHrGpdALN4g6W1',
                'BuM6KDpWiTcxvrpXywWFiw45R2RNH8WURdvqoTDV1BW4'
            ) THEN 'LetsBonk'
            ELSE 'LaunchLabs'
        END,
        account_arguments[7],
        tx_signer
),
launchlab_numbered AS (
    SELECT
        token,
        block_time AS token_created_at,
        dev AS token_creator,
        'launchlab' AS token_create_source,
        ROW_NUMBER() OVER (
            PARTITION BY token
            ORDER BY block_time ASC, dev ASC
        ) AS rn
    FROM
        launchlab_per_tx
),
launchlab_first AS (
    SELECT
        token,
        token_created_at,
        token_creator,
        token_create_source
    FROM
        launchlab_numbered
    WHERE
        rn = 1
),

-- Meteora dynamic bonding curve pool init
meteora_creates_numbered AS (
    SELECT
        base_mint AS token,
        evt_block_time AS token_created_at,
        evt_tx_signer AS token_creator,
        ROW_NUMBER() OVER (
            PARTITION BY base_mint
            ORDER BY evt_block_time ASC, evt_block_slot ASC
        ) AS rn
    FROM
        meteora_solana.dynamic_bonding_curve_evt_evtinitializepool
    WHERE
        evt_block_time <= (SELECT end_date FROM constants)
        AND evt_block_time >= (SELECT start_date FROM constants) - (SELECT creator_lookback FROM constants)
),
meteora_first AS (
    SELECT
        token,
        token_created_at,
        token_creator,
        'meteora_dbc' AS token_create_source
    FROM
        meteora_creates_numbered
    WHERE
        rn = 1
),

-- Globally earliest create among sources (same mint can only match one venue in practice)
token_creates_union AS (
    SELECT
        token,
        token_created_at,
        token_creator,
        token_create_source
    FROM
        pump_first

    UNION ALL

    SELECT
        token,
        token_created_at,
        token_creator,
        token_create_source
    FROM
        launchlab_first

    UNION ALL

    SELECT
        token,
        token_created_at,
        token_creator,
        token_create_source
    FROM
        meteora_first
),
token_origin AS (
    SELECT
        token,
        token_created_at,
        token_creator,
        token_create_source,
        ROW_NUMBER() OVER (
            PARTITION BY token
            ORDER BY token_created_at ASC, token_create_source ASC
        ) AS rn
    FROM
        token_creates_union
),
token_origin_dedup AS (
    SELECT
        token,
        token_created_at,
        token_creator,
        token_create_source
    FROM
        token_origin
    WHERE
        rn = 1
)

SELECT
    t.block_time,
    t.trade_type,
    t.token_mint,
    t.sol_amount,
    t.token_amount,
    t.amount_usd,
    t.project,
    CASE
        WHEN t.market_cap_at_trade_raw IS NULL THEN NULL
        WHEN t.market_cap_at_trade_raw < 0 THEN NULL
        WHEN t.market_cap_at_trade_raw > 1000000 THEN NULL
        ELSE t.market_cap_at_trade_raw
    END AS market_cap_at_trade,
    fb.first_buy_block_time,
    o.token_created_at,
    o.token_creator,
    o.token_create_source,
    CASE
        WHEN o.token_created_at IS NOT NULL AND fb.first_buy_block_time IS NOT NULL THEN
            date_diff('second', o.token_created_at, fb.first_buy_block_time)
    END AS seconds_from_create_to_first_buy,
    t.tx_id,
    ROW_NUMBER() OVER (ORDER BY t.block_time ASC, t.tx_index ASC) AS trade_number
FROM
    trades AS t
LEFT JOIN first_buy_per_token AS fb
    ON t.token_mint = fb.token_mint
LEFT JOIN token_origin_dedup AS o
    ON t.token_mint = o.token
ORDER BY
    t.block_time ASC,
    t.tx_index ASC
