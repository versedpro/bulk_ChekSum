WITH
constants AS (
    SELECT
        'YOUR_WALLET_ADDRESS_HERE' AS target_wallet,  -- Replace with the wallet address you want to analyze
        TIMESTAMP '2024-01-01' AS start_date,  -- Adjust start date as needed
        TIMESTAMP '2026-12-31' AS end_date    -- Adjust end date as needed
),
trades AS (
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
        -- Implied FDV-style "mc" from the trade: same as sol_general_query_3_29 `mc`.
        -- amount_usd is the trade notional in USD; divide by token leg (raw units) and scale.
        -- pow(10,6) matches Dune dex_solana.trades conventions for this metric.
        CAST(
            amount_usd * pow(10, 6) / NULLIF(
                CASE
                    WHEN token_bought_mint_address = 'So11111111111111111111111111111111111111112' THEN token_sold_amount
                    ELSE token_bought_amount
                END,
                0
            ) AS DOUBLE
        ) AS market_cap_at_trade,
        token_bought_mint_address,
        token_sold_mint_address,
        tx_id
    FROM
        dex_solana.trades t
    WHERE
        trader_id = (SELECT target_wallet FROM constants)
        AND block_time >= (SELECT start_date FROM constants)
        AND block_time <= (SELECT end_date FROM constants)
        AND token_bought_mint_address != 'Es9vMFrzaCERmJfrF4H2FYD4KCoNkY11McCe8BenwNYB'  -- Exclude WSOL
        AND token_sold_mint_address != 'EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v'  -- Exclude USDC
        AND (t.project = 'pumpdotfun' OR t.project = 'pumpswap' OR t.project = 'raydium_launchlab' OR t.project = 'raydium' OR t.project = 'meteora')
)
SELECT
    block_time,
    trade_type,
    token_mint,
    sol_amount,
    token_amount,
    amount_usd,
    project,
    market_cap_at_trade,
    tx_id,
    ROW_NUMBER() OVER (ORDER BY block_time ASC, tx_index ASC) AS trade_number
FROM trades
ORDER BY block_time ASC, tx_index ASC