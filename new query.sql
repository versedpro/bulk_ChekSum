WITH
constants AS (
    SELECT
        TIMESTAMP '2026-02-25' AS startDate,
        TIMESTAMP '2026-03-01' AS endDate,

        --------  FOR COUNT_FILTERED  ---------

        0 AS min_buy_mc,  -- k
        15 AS max_buy_mc, -- k
        0 AS min_token_age, -- seconds
        600 AS max_token_age, -- seconds
        0 AS min_first_buy, -- SOL
        10 AS max_first_buy, -- SOL 
        0 AS min_total_buy, -- SOL
        20 AS max_total_buy, -- SOL

        --------  NOT FOR COUNT_FILTERED  ---------

        2 AS rise_filter, -- multiplier
        0.7 AS down_filter, -- multiplier
        20 AS rise_filter_time, -- seconds
        true AS has_pump, -- boolean
        true AS has_launchlab, -- boolean
        true AS has_meteora, -- boolean
        false AS has_heaven, -- boolean
        2 AS bonding_filter_mode -- 1: both, 2: only bonding buy, 3: only after-bonding buy
        -- 0.01 AS min_sol_balance -- SOL
),
sol_price_table AS (
    SELECT 
        block_date,
        token_bought_amount / token_sold_amount AS price
    FROM (
        SELECT 
            block_date,
            token_bought_amount,
            token_sold_amount,
            ROW_NUMBER() OVER (PARTITION BY block_date ORDER BY block_time) as rn
        FROM dex_solana.trades 
        WHERE 
            block_time >= TIMESTAMP '2025-12-10'
            AND project = 'raydium'
            AND token_bought_mint_address = 'EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v'
            AND project_program_id = '3ucNos4NbumPLZNWztqGHNFFgkHeRMBQAVemeeomsUxv'
            AND token_sold_amount > 1
    )
    WHERE rn = 1
),
latest_sol_price AS (
    SELECT price as latest_price
    FROM sol_price_table
    ORDER BY block_date DESC
    LIMIT 1
),
pump_launchlab_meteora_trades AS (
    SELECT
        (
            CASE
                WHEN token_bought_mint_address = 'So11111111111111111111111111111111111111112' THEN token_sold_mint_address
                ELSE token_bought_mint_address
            END
        ) AS token,
        trader_id AS wallet,
        (
            CASE
                WHEN token_bought_mint_address = 'So11111111111111111111111111111111111111112' THEN 'sell'
                ELSE 'buy'
            END
        ) AS swap_type,
        (
            CASE
                WHEN token_bought_mint_address = 'So11111111111111111111111111111111111111112' THEN token_bought_amount
                ELSE token_sold_amount
            END
        ) AS sol_amount,
        (
            CASE
                WHEN token_bought_mint_address = 'So11111111111111111111111111111111111111112' THEN token_sold_amount
                ELSE token_bought_amount
            END
        ) AS token_amount,
        -- Ensure mc is DOUBLE for both sides of the UNION
        CAST(amount_usd * pow(10, 6) / (
            CASE
                WHEN token_bought_mint_address = 'So11111111111111111111111111111111111111112' THEN token_sold_amount
                ELSE token_bought_amount
            END
        ) AS DOUBLE) AS mc,
        block_time,
        block_slot,
        amount_usd,
        (
            CASE
                WHEN project = 'pumpdotfun' THEN 'pump'
                WHEN project = 'pumpswap' THEN 'pump-mig'
                WHEN project = 'raydium_launchlab' THEN 'launchlab'
                WHEN project = 'raydium' THEN 'launchlab-mig'
            END
        ) AS project
    FROM
        dex_solana.trades t
    WHERE
        block_time >= (
            SELECT startDate FROM constants
        ) AND block_time <= (SELECT endDate FROM constants)
        AND block_time <= (SELECT endDate FROM constants)
        AND (
            ((SELECT has_pump FROM constants) AND (project = 'pumpdotfun' OR project = 'pumpswap'))
            OR
            ((SELECT has_launchlab FROM constants) AND (project = 'raydium_launchlab' OR project = 'raydium'))
            OR
            ((SELECT has_meteora FROM constants) AND (project = 'meteora' AND version IN (3, 4)))
        )
        AND token_bought_mint_address NOT IN ('Es9vMFrzaCERmJfrF4H2FYD4KCoNkY11McCe8BenwNYB', 'USD1ttGY1N17NEEHLmELoaybftRBUSErhqYiQzvEmuB')
        AND token_sold_mint_address NOT IN ('EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v', 'USD1ttGY1N17NEEHLmELoaybftRBUSErhqYiQzvEmuB')
    ORDER BY block_time ASC
),
trades AS (
    SELECT 
        token,
        wallet,
        swap_type,
        sol_amount,
        token_amount,
        mc,
        project, 
        block_time,
        block_slot,
        amount_usd
    FROM (
        SELECT 
            token,
            wallet,
            swap_type,
            sol_amount,
            token_amount,
            mc,
            project, 
            CAST(block_time AS TIMESTAMP) AS block_time, -- Cast back to TIMESTAMP for downstream use
            block_slot,
            amount_usd
        FROM pump_launchlab_meteora_trades

        -- UNION ALL

        -- SELECT 
        --     mbt.token,
        --     mbt.wallet,
        --     mbt.trade_type AS swap_type,
        --     CASE 
        --         WHEN mbt.quote_mint = 'sol' THEN mbt.base_amount
        --         ELSE mbt.base_amount / COALESCE(spt.price, lsp.latest_price, 185)
        --     END AS sol_amount,
        --     mbt.token_amount, 
        --     CASE 
        --         WHEN mbt.quote_mint = 'sol' THEN mbt.base_amount * COALESCE(spt.price, lsp.latest_price, 185) * mbt.pre_supply / mbt.token_amount / 1000
        --         ELSE mbt.base_amount * mbt.pre_supply / mbt.token_amount / 1000
        --     END AS mc,
        --     mbt.project, 
        --     mbt.block_time,
        --     mbt.block_slot,
        --     CASE 
        --         WHEN mbt.quote_mint = 'sol' THEN mbt.base_amount * COALESCE(spt.price, lsp.latest_price, 185)
        --         ELSE mbt.base_amount
        --     END AS amount_usd
        -- FROM (
        --     SELECT * FROM meteora_bonding_pre_trades
        --     UNION ALL
        --     SELECT * FROM meteora_migrated_pre_trades
        -- ) mbt
        -- LEFT JOIN sol_price_table spt
        --     ON spt.block_date = mbt.block_date
        -- CROSS JOIN latest_sol_price lsp
        -- WHERE (SELECT has_meteora FROM constants)

        -- UNION ALL

        -- SELECT 
        --     token,
        --     wallet,
        --     swap_type,
        --     sol_amount,
        --     token_amount,
        --     mc,
        --     project, 
        --     CAST(block_time AS TIMESTAMP) AS block_time, -- Cast back to TIMESTAMP for downstream use
        --     block_slot,
        --     amount_usd
        -- FROM letsbonk_usd1_trade_transactions
    )
    ORDER BY block_slot ASC
),
trades_for_ath AS (
    SELECT token, mc, block_time, block_slot
    FROM trades
    WHERE swap_type = 'buy' AND amount_usd > 50 AND amount_usd < 1000
),
tokens_ath AS (
    SELECT
        token,
        mc AS ath_mc,
        block_time AS ath_block_time,
        block_slot AS ath_block_slot
    FROM (
        SELECT
            token,
            mc,
            block_time,
            block_slot,
            ROW_NUMBER() OVER (PARTITION BY token ORDER BY mc DESC) AS rn
        FROM trades_for_ath
    ) t
    WHERE rn = 1
),
migrations AS (
    SELECT
        token,
        block_time AS mig_block_time,
        block_slot AS mig_block_slot
    FROM (
        SELECT
            token,
            block_time,
            block_slot,
            ROW_NUMBER() OVER (PARTITION BY token ORDER BY block_slot ASC) AS rn
        FROM trades
        WHERE project IN ('pump-mig', 'launchlab-mig', 'meteora-mig')
    ) t
    WHERE rn = 1
    -- UNION ALL
    -- SELECT
    --     mt.token,
    --     mt.block_time AS mig_block_time,
    --     mt.block_slot AS mig_block_slot
    -- FROM meteora_migrated_tokens mt
),
creators AS (
    SELECT 
        token, 
        dev AS creator,
        block_time
    FROM 
        dune.nezha_family.result_token_creators
    -- SELECT
    --     token,
    --     block_time
    -- FROM (
    --     SELECT
    --         token,
    --         block_time,
    --         ROW_NUMBER() OVER (PARTITION BY token ORDER BY block_slot ASC) AS rn
    --     FROM trades
    --     WHERE project IN ('pump', 'launchlab', 'heaven', 'meteoradbc')
    -- ) t
    -- WHERE rn = 1
    -- -- UNION ALL
    -- -- SELECT
    -- --     mt.token,
    -- --     mt.block_time
    -- -- FROM meteora_bonding_tokens mt
),
creators_aggregates AS (
    SELECT
        t1.*
    FROM creators t1
    -- LEFT JOIN dune.nezha_family.result_token_creators t2 ON t1.token = t2.token
),
first_buy_mc AS (
    SELECT
        wallet,
        token,
        mc AS buy_mc,
        sol_amount AS buy_sol,
        project,
        block_time AS buy_block_time,
        block_slot AS buy_block_slot
    FROM (
        SELECT
            wallet,
            token,
            mc,
            project,
            block_time,
            block_slot,
            sol_amount,
            ROW_NUMBER() OVER (PARTITION BY wallet, token ORDER BY block_time) AS rn
        FROM trades
        WHERE swap_type = 'buy'
    ) t
    WHERE rn = 1
), 
-- balance_filtered AS (
--     SELECT address
--     FROM solana_utils.latest_balances
--     WHERE sol_balance >= (SELECT min_sol_balance FROM constants)
-- ),
trade_aggregates AS (
    SELECT
        t.wallet,
        t.token,
        SUM(CASE WHEN t.swap_type = 'buy' THEN -t.sol_amount ELSE t.sol_amount END) AS tokenProfit,
        SUM(CASE WHEN t.swap_type = 'buy' THEN t.sol_amount ELSE 0 END) AS total_buy_sol,
        SUM(CASE WHEN t.swap_type = 'sell' THEN t.sol_amount ELSE 0 END) AS total_sell_sol,
        SUM(CASE WHEN t.swap_type = 'buy' THEN t.token_amount ELSE 0 END) AS total_buy_token,
        SUM(CASE WHEN t.swap_type = 'sell' THEN t.token_amount ELSE 0 END) AS total_sell_token,
        COUNT_IF(t.swap_type = 'buy') AS buy_count,
        COUNT_IF(t.swap_type = 'sell') AS sell_count,
        MIN(CASE WHEN t.swap_type = 'sell' THEN t.block_time END) AS min_sell_time,
        MIN(CASE WHEN t.swap_type = 'buy' THEN t.block_time END) AS min_buy_time,
        MIN(t.block_time) AS firstTradeTime
    FROM trades t
    -- INNER JOIN balance_filtered bf ON t.wallet = bf.address
    GROUP BY t.wallet, t.token
),
initialTradeTokens AS (
    SELECT
        ta.wallet,
        ta.token,
        ta.firstTradeTime,
        ta.tokenProfit,
        ta.total_buy_sol,
        ta.total_sell_sol,
        ta.total_buy_token,
        ta.total_sell_token,
        ta.buy_count,
        ta.sell_count,
        (ta.min_sell_time - ta.min_buy_time) AS deltaTimeForBS,
        CASE WHEN ta.total_buy_sol > 0 THEN ta.total_sell_sol / ta.total_buy_sol ELSE 0 END AS pnl,
        fb.buy_mc AS first_buy_mc,
        fb.project AS first_buy_project,
        fb.buy_sol AS first_buy_sol,
        tath.ath_mc,
        tath.ath_mc / fb.buy_mc AS max_rise,
        CASE WHEN fb.buy_block_slot < tath.ath_block_slot THEN 1 ELSE 0 END AS is_buy_before_ath,
        CASE WHEN ta.min_sell_time > m.mig_block_time THEN 1 ELSE 0 END AS is_sell_after_mig,
        CASE WHEN fb.buy_block_slot < COALESCE(m.mig_block_slot, 0) THEN 1 ELSE 0 END AS is_mig,
        CASE WHEN fb.buy_block_slot >= COALESCE(m.mig_block_slot, 0) - 2 AND COALESCE(m.mig_block_slot, 0) > 0 THEN 1 ELSE 0 END AS is_bundle,
        fb.buy_block_slot,
        COALESCE(m.mig_block_slot, 0) AS mig_block_slot,
        date_diff('second', c.block_time, fb.buy_block_time) AS token_age,
        date_diff('second', fb.buy_block_time, m.mig_block_time) AS mig_time,
        c.creator AS creator,
        -- fb.buy_block_slot,
        date_diff('second', c.block_time, fb.buy_block_time) AS token_age_seconds
    FROM trade_aggregates ta
    INNER JOIN first_buy_mc fb ON ta.wallet = fb.wallet AND ta.token = fb.token
    INNER JOIN tokens_ath tath ON ta.token = tath.token
    LEFT JOIN migrations m ON ta.token = m.token
    INNER JOIN creators_aggregates c ON ta.token = c.token
),
first_rise AS (
    SELECT
        itt.token,
        itt.wallet,
        MIN(CASE WHEN t.mc >= 2 * itt.first_buy_mc THEN t.block_time END) AS first_2x_block_time,
        MIN(CASE WHEN t.mc >= 3 * itt.first_buy_mc THEN t.block_time END) AS first_3x_block_time,
        MIN(CASE WHEN t.mc >= 5 * itt.first_buy_mc THEN t.block_time END) AS first_5x_block_time,
        MIN(CASE WHEN t.mc >= itt.first_buy_mc * (SELECT rise_filter FROM constants) THEN t.block_time END) AS first_rise_block_time,
        MIN(CASE WHEN t.mc <= itt.first_buy_mc * (SELECT down_filter FROM constants) THEN t.block_time END) AS first_down_block_time
    FROM initialTradeTokens itt
    JOIN trades_for_ath t ON t.token = itt.token AND t.block_time > itt.firstTradeTime
    GROUP BY itt.token, itt.wallet
),
initialWithRiseDuration AS (
    SELECT
        itt.*,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_2x_block_time), -1) AS first_2x_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_3x_block_time), -1) AS first_3x_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_5x_block_time), -1) AS first_5x_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_rise_block_time), -1) AS first_rise_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_down_block_time), -1) AS first_down_duration
    FROM initialTradeTokens itt
    LEFT JOIN first_rise fx ON itt.token = fx.token AND itt.wallet = fx.wallet
),
filteredTokens AS (
    SELECT
        it.*,
        c.*,
        (
            first_buy_mc >= c.min_buy_mc AND first_buy_mc <= c.max_buy_mc AND
            token_age >= c.min_token_age AND token_age <= c.max_token_age AND
            (
                (c.bonding_filter_mode = 2 AND first_buy_project IN ('pump', 'launchlab', 'meteoradbc', 'heaven')) OR 
                (c.bonding_filter_mode = 3 AND first_buy_project NOT IN ('pump', 'launchlab', 'meteoradbc')) OR
                c.bonding_filter_mode = 1
            ) AND
            first_buy_sol >= c.min_first_buy AND first_buy_sol <= c.max_first_buy AND
            total_buy_sol >= c.min_total_buy AND total_buy_sol <= c.max_total_buy
        ) AS is_filtered,
        IF(first_buy_project NOT IN ('pump', 'launchlab', 'meteoradbc', 'heaven'), true, false) AS after_mig_trade,
        IF(token IN (SELECT token FROM dune.nezha_family.result_token_blacklist), true, false) AS is_blacklisted
    FROM initialWithRiseDuration it
    CROSS JOIN constants c
    WHERE total_buy_token >= total_sell_token - 1
),
walletInfo AS (
    SELECT
        wallet,
        MIN(firstTradeTime) AS first_trade,
        MAX(firstTradeTime) AS last_trade,
        SUM(CASE WHEN is_filtered THEN total_buy_sol ELSE 0 END) AS buy_sol,
        SUM(CASE WHEN is_filtered THEN total_sell_sol ELSE 0 END) AS sell_sol,
        SUM(CASE WHEN is_filtered THEN tokenProfit ELSE 0 END) AS totalProfit,
        MAX(CASE WHEN is_filtered THEN pnl ELSE 0 END) AS max_pnl,
        SUM(CASE WHEN is_filtered THEN LN(pnl + 1) / LN(2) ELSE 0 END) / NULLIF(COUNT_IF(is_filtered), 0) AS pnl_log,
        -- SUM(CASE WHEN is_filtered THEN LN(hold_pnl + 1) / LN(2) ELSE 0 END) / NULLIF(COUNT_IF(is_filtered), 0) AS hold_pnl_log,
        SUM(CASE WHEN is_filtered THEN LN(ath_mc / first_buy_mc) / LN(2) ELSE 0 END) / NULLIF(COUNT_IF(is_filtered), 0) AS rise_log,
        (SUM(CASE WHEN is_filtered THEN total_sell_sol ELSE 0 END) - SUM(CASE WHEN is_filtered THEN total_buy_sol ELSE 0 END)) 
            / NULLIF(SUM(CASE WHEN is_filtered THEN total_buy_sol ELSE 0 END), 0) AS totalpnl,
        SUM(CASE WHEN is_filtered THEN buy_count ELSE 0 END) * 1.0 / NULLIF(COUNT_IF(is_filtered), 0) AS avg_buy_count,
        SUM(CASE WHEN is_filtered THEN sell_count ELSE 0 END) * 1.0 / NULLIF(COUNT_IF(is_filtered), 0) AS avg_sell_count,
        COUNT_IF(after_mig_trade) AS after_mig_count,
        COUNT_IF(is_filtered) AS count_filtered,
        COUNT_IF(is_filtered AND is_bundle = 1) AS bundle_count,
        COUNT_IF(is_filtered AND first_rise_duration >= 0) AS rise_rise,
        COUNT_IF(
            is_filtered AND 
            first_rise_duration >= 0 AND 
            first_rise_duration <= (SELECT rise_filter_time FROM constants) AND 
            (
                first_down_duration = -1 OR
                first_down_duration > (SELECT rise_filter_time FROM constants)
            )
        ) AS count_rise_filter,
        COUNT_IF(is_filtered AND first_2x_duration >= 0) AS went_2x,
        COUNT_IF(is_filtered AND first_3x_duration >= 0) AS went_3x,
        COUNT_IF(is_filtered AND first_5x_duration >= 0) AS went_5x,
        SUM(CASE WHEN is_filtered AND first_2x_duration >= 0 THEN first_2x_duration ELSE 0 END) AS went_2x_time,
        SUM(CASE WHEN is_filtered AND first_3x_duration >= 0 THEN first_3x_duration ELSE 0 END) AS went_3x_time,
        SUM(CASE WHEN is_filtered AND first_5x_duration >= 0 THEN first_5x_duration ELSE 0 END) AS went_5x_time,
        SUM(CASE WHEN is_filtered AND first_rise_duration >= 0 THEN first_rise_duration ELSE 0 END) AS rise_rise_time,
        COUNT_IF(is_filtered AND pnl >= 1) AS pnl_1x,
        COUNT_IF(is_filtered AND pnl >= 2) AS pnl_2x,
        COUNT_IF(is_filtered AND pnl >= 3) AS pnl_3x,
        COUNT_IF(is_filtered AND pnl >= 5) AS pnl_5x,
        COUNT_IF(is_filtered AND is_mig = 1) AS migrated_count,
        SUM(CASE WHEN is_filtered AND is_mig = 1 THEN mig_time ELSE 0 END) AS mig_time,
        COUNT_IF(is_filtered AND is_buy_before_ath = 1) AS buy_before_ath_count,
        COUNT_IF(is_filtered AND is_sell_after_mig = 1) AS sell_after_mig_count,
        COUNT_IF(is_blacklisted) AS blacklist_count,
        COUNT_IF(is_filtered AND creator = wallet) AS created_count,
        COUNT(DISTINCT token) AS total_token_count,
        COUNT_IF(first_buy_project = 'meteoradbc' OR first_buy_project = 'meteora-mig') AS meteora_count,
        COUNT_IF(first_buy_project = 'pump' OR first_buy_project = 'pump-mig') AS pump_count,
        COUNT_IF(first_buy_project = 'launchlab' OR first_buy_project = 'launchlab-mig') AS launchlab_count,
        COUNT_IF(is_filtered AND (first_buy_project = 'meteoradbc' OR first_buy_project = 'meteora-mig')) AS meteora_valid_count,
        COUNT_IF(is_filtered AND (first_buy_project = 'pump' OR first_buy_project = 'pump-mig')) AS pump_valid_count,
        COUNT_IF(is_filtered AND (first_buy_project = 'launchlab' OR first_buy_project = 'launchlab-mig')) AS launchlab_valid_count,
        SLICE(ARRAY_AGG(
            token
        ), 1, 20) AS tokens
    FROM filteredTokens
    GROUP BY wallet
),
results AS (
    SELECT
        wi.wallet AS address,
        totalpnl,
        CASE WHEN count_filtered > 0 THEN count_rise_filter * 100.0 / count_filtered ELSE 0 END AS rise_cond_met,
        CASE WHEN count_filtered > 0 THEN went_2x * 100.0 / count_filtered ELSE 0 END AS went_2x,
        CASE WHEN count_filtered > 0 THEN went_3x * 100.0 / count_filtered ELSE 0 END AS went_3x,
        CASE WHEN count_filtered > 0 THEN went_5x * 100.0 / count_filtered ELSE 0 END AS went_5x,
        CAST(count_filtered as double) / CAST(total_token_count as double) AS filtered_percentage,
        totalProfit,
        max_pnl,
        -- pnl_log,
        total_token_count,
        count_filtered,
        after_mig_count,
        created_count,
        meteora_count,
        pump_count,
        -- avg_buy_count,
        -- avg_sell_count,
        launchlab_count,
        meteora_valid_count,
        pump_valid_count,
        launchlab_valid_count,
        -- migrated_count,
        -- fake_seller,
        -- last_trade,
        -- COALESCE(sw.silence, 0) AS silence_days,
        -- CASE WHEN count_filtered > 0 THEN mig_time / count_filtered ELSE 0 END AS avg_mig_time,
        CASE WHEN count_filtered > 0 THEN rise_rise * 100.0 / count_filtered ELSE 0 END AS rise_cond,
        CASE WHEN went_2x > 0 THEN went_2x_time / went_2x ELSE 0 END AS w_2x_time,
        CASE WHEN went_3x > 0 THEN went_3x_time / went_3x ELSE 0 END AS w_3x_time,
        CASE WHEN went_5x > 0 THEN went_5x_time / went_5x ELSE 0 END AS w_5x_time,
        CASE WHEN count_filtered > 0 THEN pnl_2x * 100.0 / count_filtered ELSE 0 END AS pnl_2x_percentage,
        CASE WHEN count_filtered > 0 THEN pnl_3x * 100.0/ count_filtered ELSE 0 END AS pnl_3x_percentage,
        CASE WHEN count_filtered > 0 THEN pnl_5x * 100.0/ count_filtered ELSE 0 END AS pnl_5x_percentage,
        CASE WHEN count_filtered > 0 THEN bundle_count * 100.0 / count_filtered ELSE 0 END AS bundle_ratio,
        CASE WHEN count_filtered > 0 THEN migrated_count * 100.0 / count_filtered ELSE 0 END AS migration_ratio,
        CASE WHEN count_filtered > 0 THEN buy_before_ath_count * 100.0 / count_filtered ELSE 0 END AS buy_before_ath,
        CASE WHEN count_filtered > 0 THEN sell_after_mig_count * 100.0 / count_filtered ELSE 0 END AS sell_after_mig,
        CASE WHEN count_filtered > 0 THEN pnl_1x * 100.0 / count_filtered ELSE 0 END AS win_rate,
        buy_sol,
        sell_sol,
        rise_log,
        pnl_2x AS pnl_2x_count,
        pnl_3x AS pnl_3x_count,
        pnl_5x AS pnl_5x_count,
        went_2x AS went_2x_count,
        went_3x AS went_3x_count,
        went_5x AS went_5x_count,
        blacklist_count AS black_count,
        json_format(CAST(wi.tokens AS JSON)) AS tokens
        -- st.valid_count AS valid_sol_transfer_count
    FROM walletInfo wi
    -- LEFT JOIN dune.ivoshere1123.result_sol_transfers st ON st.to_owner = wi.wallet
    WHERE count_filtered > 0
)

SELECT 
    address,
    totalpnl,
    rise_cond_met,
    total_token_count,
    count_filtered,
    created_count,
    went_2x,
    went_3x,
    went_5x,
    went_2x_count,
    went_3x_count,
    went_5x_count,
    pnl_2x_percentage,
    pnl_3x_percentage,
    pnl_5x_percentage,
    pnl_2x_count,
    pnl_3x_count,
    pnl_5x_count,
    win_rate,
    buy_sol,
    sell_sol,
    black_count,
    tokens
FROM results r
WHERE 
    r.total_token_count BETWEEN 2 AND 50 -- total token count

    -- AND r.count_filtered BETWEEN 1 AND 5
    AND r.count_filtered * 100 / r.total_token_count > 20

    AND r.rise_cond_met >= 30 -- rise condition percentage
    
    AND r.black_count < 2  -- blacklisted count
    AND r.created_count < 2

    
    -- AND r.win_rate >= 60 -- win rate

    AND r.went_3x >= 20 -- ATH 2x percentage
    -- AND r.went_3x_count >= 1 -- ATH 3x percentage

ORDER BY r.totalpnl DESC