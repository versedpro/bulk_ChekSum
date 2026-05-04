WITH
constants AS (
    SELECT
        TIMESTAMP '2026-03-13' AS startDate,
        0 AS min_buy_mc,
        20 AS max_buy_mc,
        0 AS min_token_age,
        10 AS max_token_age,
        0.1 AS min_first_buy,
        10 AS max_first_buy,
        0.1 AS min_total_buy,
        100 AS max_total_buy,
        3 AS rise_filter,
        30 AS rise_filter_time,
        30 AS dump_percent,
        true AS include_pump,
        true AS include_launchlab,
        true AS include_meteora,
        1 AS bonding_selection_mode -- 1: only bonding buy, 2: only after-bonding buy, 3: both
        -- 0.1 AS min_balance
),
trades AS (
    SELECT
        CASE
            WHEN token_bought_mint_address = 'So11111111111111111111111111111111111111112' THEN token_sold_mint_address
            ELSE token_bought_mint_address
        END AS token,
        trader_id AS wallet,
        CASE
            WHEN token_bought_mint_address = 'So11111111111111111111111111111111111111112' THEN 'sell'
            ELSE 'buy'
        END AS swap_type,
        CASE
            WHEN token_bought_mint_address = 'So11111111111111111111111111111111111111112' THEN token_bought_amount
            ELSE token_sold_amount
        END AS sol_amount,
        CASE
            WHEN token_bought_mint_address = 'So11111111111111111111111111111111111111112' THEN token_sold_amount
            ELSE token_bought_amount
        END AS token_amount,
        CAST(amount_usd * pow(10, 6) / (
            CASE
                WHEN token_bought_mint_address = 'So11111111111111111111111111111111111111112' THEN token_sold_amount
                ELSE token_bought_amount
            END
        ) AS DOUBLE) AS mc,
        block_time,
        block_slot,
        amount_usd,
        CASE
            WHEN project = 'pumpdotfun' THEN 'pump'
            WHEN project = 'pumpswap' THEN 'pump-mig'
            WHEN project = 'raydium_launchlab' THEN 'launchlab'
            WHEN project = 'raydium' THEN 'launchlab-mig'
            WHEN project = 'meteora' AND version = 3 THEN 'meteora-mig'
            WHEN project = 'meteora' AND version = 4 THEN 'meteoradbc'
        END AS project,
        tx_index
    FROM
        dex_solana.trades t
    WHERE
        block_time >= (SELECT startDate FROM constants)
        AND token_bought_mint_address != 'Es9vMFrzaCERmJfrF4H2FYD4KCoNkY11McCe8BenwNYB'
        AND token_sold_mint_address != 'EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v'
        AND (t.project = 'pumpdotfun' OR t.project = 'pumpswap' OR t.project = 'raydium_launchlab' OR t.project = 'raydium' OR t.project = 'meteora' AND t.version = 3 OR t.project = 'meteora' AND t.version = 4)
),
trades_for_ath_temp AS (
    SELECT 
        token, 
        MIN_BY(mc, tx_index) AS mc, 
        MIN_BY(block_time, tx_index) AS block_time, 
        MIN(tx_index) AS tx_index,
        block_slot,
        ROW_NUMBER() OVER (PARTITION BY token, block_slot ORDER BY MIN(tx_index) ASC) AS rn
    FROM trades
    WHERE swap_type = 'buy' AND sol_amount >= 0.2 AND sol_amount <= 0.5
    GROUP BY token, block_slot
),
trades_for_ath AS (
    SELECT * FROM trades_for_ath_temp  WHERE rn % 20 = 1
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
        mint AS token,
        evt_block_time AS mig_block_time,
        evt_block_slot AS mig_block_slot
    FROM pumpdotfun_solana.pump_evt_completeevent
    WHERE evt_block_time >= (NOW() - INTERVAL '20' day)
        
    UNION ALL

    SELECT 
        account_base_mint AS token,
        call_block_time AS mig_block_time,
        call_block_slot AS mig_block_slot
    FROM raydium_solana.raydium_launchpad_call_migrate_to_cpswap
    WHERE call_block_time >= (NOW() - INTERVAL '20' day)

    UNION ALL

    SELECT 
        account_base_mint AS token,
        call_block_time AS mig_block_time,
        call_block_slot AS mig_block_slot
    FROM meteora_solana.dynamic_bonding_curve_call_migration_damm_v2 
    WHERE call_block_time >= (NOW() - INTERVAL '20' day)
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
trade_aggregates AS (
    SELECT
        t.wallet,
        t.token,
        SUM(CASE WHEN t.swap_type = 'buy' THEN -t.sol_amount ELSE t.sol_amount END) AS tokenProfit,
        SUM(CASE WHEN t.swap_type = 'buy' THEN t.sol_amount ELSE 0 END) AS total_buy_sol,
        SUM(CASE WHEN t.swap_type = 'sell' THEN t.sol_amount ELSE 0 END) AS total_sell_sol,
        COUNT_IF(t.swap_type = 'buy') AS buy_count,
        COUNT_IF(t.swap_type = 'sell') AS sell_count,
        SUM(CASE WHEN t.swap_type = 'buy' THEN t.token_amount ELSE 0 END) AS total_buy_token,
        SUM(CASE WHEN t.swap_type = 'sell' THEN t.token_amount ELSE 0 END) AS total_sell_token,
        MIN(CASE WHEN t.swap_type = 'sell' THEN t.block_time END) AS min_sell_time,
        MIN(CASE WHEN t.swap_type = 'buy' THEN t.block_time END) AS min_buy_time,
        MIN(t.block_time) AS firstTradeTime
    FROM trades t
    GROUP BY t.wallet, t.token
),
initialTradeTokens_temp AS (
    SELECT
        ta.wallet,
        ta.token,
        ta.firstTradeTime,
        ta.tokenProfit,
        ta.total_buy_sol,
        ta.total_sell_sol,
        ta.buy_count,
        ta.sell_count,
        ta.total_buy_token,
        ta.total_sell_token,
        (ta.min_sell_time - ta.min_buy_time) AS deltaTimeForBS,
        CASE WHEN ta.total_buy_sol > 0 THEN ta.total_sell_sol / ta.total_buy_sol ELSE 0 END AS pnl,
        fb.buy_mc AS first_buy_mc,
        fb.project AS first_buy_project,
        fb.buy_sol AS first_buy_sol,
        COALESCE(tath.ath_mc, fb.buy_mc) AS ath_mc,
        COALESCE(tath.ath_mc, fb.buy_mc) / fb.buy_mc AS max_rise,
        CASE WHEN fb.buy_block_slot < COALESCE(m.mig_block_slot, 0) THEN 1 ELSE 0 END AS is_mig,
        CASE WHEN fb.buy_block_slot >= COALESCE(m.mig_block_slot, 0) - 2 AND COALESCE(m.mig_block_slot, 0) > 0 THEN 1 ELSE 0 END AS is_bundle,
        fb.buy_block_slot,
        COALESCE(m.mig_block_slot, 0) AS mig_block_slot,
        date_diff(
            'second',
            COALESCE(c.block_time, (NOW() - INTERVAL '20' day)),
            fb.buy_block_time
        ) AS token_age,
        date_diff('second', fb.buy_block_time, m.mig_block_time) AS mig_time,
        CASE WHEN ta.wallet = c.dev THEN 1 ELSE 0 END AS is_creator,
        CASE WHEN fake.token IS NOT NULL THEN 1 ELSE 0 END AS is_fake,
        ROW_NUMBER() OVER (PARTITION BY ta.wallet, ta.token ORDER BY ta.firstTradeTime) AS rn
    FROM trade_aggregates ta
    LEFT JOIN first_buy_mc fb ON ta.wallet = fb.wallet AND ta.token = fb.token
    LEFT JOIN tokens_ath tath ON ta.token = tath.token
    LEFT JOIN migrations m ON ta.token = m.token
    LEFT JOIN dune.sutomo13_team_e2b87304.result_creators c ON ta.token = c.token
    LEFT JOIN dune.sutomo13_team_e2b87304.result_fake_tokens fake ON ta.token = fake.token
),
initialTradeTokens AS (
    SELECT *
    FROM initialTradeTokens_temp
    WHERE rn = 1
),
first_rise AS (
    SELECT
        itt.token,
        itt.wallet,
        MIN(CASE WHEN t.mc >= 2 * itt.first_buy_mc THEN t.block_time END) AS first_2x_block_time,
        MIN(CASE WHEN t.mc >= 3 * itt.first_buy_mc THEN t.block_time END) AS first_3x_block_time,
        MIN(CASE WHEN t.mc >= 5 * itt.first_buy_mc THEN t.block_time END) AS first_5x_block_time,
        MIN(CASE WHEN t.mc <= itt.first_buy_mc * (1 - (SELECT dump_percent FROM constants) / 100) THEN t.block_time END) AS first_dump_block_time,
        MIN(CASE WHEN t.mc >= itt.first_buy_mc * (SELECT rise_filter FROM constants) THEN t.block_time END) AS first_rise_block_time
    FROM initialTradeTokens itt
    JOIN trades_for_ath t ON t.token = itt.token AND t.block_time > itt.firstTradeTime AND t.block_time < itt.firstTradeTime + INTERVAL '15' minute
    GROUP BY itt.token, itt.wallet
),
initialWithRiseDuration AS (
    SELECT
        itt.*,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_2x_block_time), -1) AS first_2x_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_3x_block_time), -1) AS first_3x_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_5x_block_time), -1) AS first_5x_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_rise_block_time), -1) AS first_rise_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_dump_block_time), -1) AS first_dump_duration
    FROM initialTradeTokens itt
    LEFT JOIN first_rise fx ON itt.token = fx.token AND itt.wallet = fx.wallet
),
filteredTokens AS (
    SELECT
        it.*,
        (
            first_buy_mc >= c.min_buy_mc AND first_buy_mc <= c.max_buy_mc AND
            token_age >= c.min_token_age AND token_age <= c.max_token_age AND
            (
                (c.bonding_selection_mode = 1 AND first_buy_project IN ('pump', 'launchlab', 'meteoradbc')) OR 
                (c.bonding_selection_mode = 2 AND first_buy_project NOT IN ('pump', 'launchlab', 'meteoradbc')) OR
                c.bonding_selection_mode = 3
            ) AND
            (
                (c.include_pump AND first_buy_project IN ('pump', 'pump-mig')) OR
                (c.include_launchlab AND first_buy_project IN ('launchlab', 'launchlab-mig')) OR
                (c.include_meteora AND first_buy_project IN ('meteoradbc', 'meteora-mig'))
            ) AND
            first_buy_sol >= c.min_first_buy AND first_buy_sol <= c.max_first_buy AND
            total_buy_sol >= c.min_total_buy AND total_buy_sol <= c.max_total_buy
        ) AS is_valid
    FROM initialWithRiseDuration it
    CROSS JOIN constants c
    WHERE total_buy_token >= total_sell_token - 1
),
walletInfo AS (
    SELECT
        ft.wallet,
        MIN(firstTradeTime) AS first_trade,
        MAX(firstTradeTime) AS last_trade,
        SUM(CASE WHEN is_valid THEN total_buy_sol ELSE 0 END) AS buy_sol,
        SUM(CASE WHEN is_valid THEN total_sell_sol ELSE 0 END) AS sell_sol,
        SUM(CASE WHEN is_valid THEN tokenProfit ELSE 0 END) AS totalProfit,
        SUM(CASE WHEN is_valid THEN LN(pnl + 1) / LN(2) ELSE 0 END) / COUNT_IF(is_valid) AS pnl_log,
        SUM(CASE WHEN is_valid THEN LN(ath_mc / first_buy_mc) / LN(2) ELSE 0 END) / COUNT_IF(is_valid) AS rise_log,
        (SUM(CASE WHEN is_valid THEN total_sell_sol ELSE 0 END) - SUM(CASE WHEN is_valid THEN total_buy_sol ELSE 0 END)) 
            / NULLIF(SUM(CASE WHEN is_valid THEN total_buy_sol ELSE 0 END), 0) AS totalpnl,
        COUNT_IF(is_valid) AS count,
        COUNT_IF(is_valid AND is_bundle = 1) AS bundle_count,
        COUNT_IF(is_valid AND first_rise_duration >= 0) AS rise_rise,
        COUNT_IF(is_valid AND first_rise_duration >= 0 AND first_rise_duration <= (SELECT rise_filter_time FROM constants)) AS rise_rise_filter,
        COUNT_IF(is_valid AND first_2x_duration >= 0) AS rise_2x,
        COUNT_IF(is_valid AND first_3x_duration >= 0) AS rise_3x,
        COUNT_IF(is_valid AND first_5x_duration >= 0) AS rise_5x,
        SUM(CASE WHEN is_valid AND first_2x_duration >= 0 THEN first_2x_duration ELSE 0 END) AS rise_2x_time,
        SUM(CASE WHEN is_valid AND first_3x_duration >= 0 THEN first_3x_duration ELSE 0 END) AS rise_3x_time,
        SUM(CASE WHEN is_valid AND first_5x_duration >= 0 THEN first_5x_duration ELSE 0 END) AS rise_5x_time,
        SUM(CASE WHEN is_valid AND first_rise_duration >= 0 THEN first_rise_duration ELSE 0 END) AS rise_rise_time,
        COUNT_IF(is_valid AND pnl >= 0.8) AS pnl_1x,
        COUNT_IF(is_valid AND pnl >= 2) AS pnl_2x,
        COUNT_IF(is_valid AND pnl >= 3) AS pnl_3x,
        COUNT_IF(is_valid AND is_mig = 1) AS mig_count,
        SUM(CASE WHEN is_valid AND is_mig = 1 THEN mig_time ELSE 0 END) AS mig_time,
        COUNT(DISTINCT ft.token) AS token_count,
        COUNT_IF(first_buy_project = 'pump' OR first_buy_project = 'launchlab' OR first_buy_project = 'meteoradbc') AS bonding_count,
        COUNT_IF(first_buy_project = 'meteoradbc' OR first_buy_project = 'meteora-mig') AS meteora_count,
        COUNT_IF(first_buy_project = 'pump' OR first_buy_project = 'pump-mig') AS pump_count,
        COUNT_IF(first_buy_project = 'launchlab' OR first_buy_project = 'launchlab-mig') AS launchlab_count,
        COUNT_IF(is_valid AND (first_buy_project = 'meteoradbc' OR first_buy_project = 'meteora-mig')) AS meteora_valid_count,
        COUNT_IF(is_valid AND (first_buy_project = 'pump' OR first_buy_project = 'pump-mig')) AS pump_valid_count,
        COUNT_IF(is_valid AND (first_buy_project = 'launchlab' OR first_buy_project = 'launchlab-mig')) AS launchlab_valid_count,
        COUNT_IF(is_valid AND is_creator = 1) AS creator_count,
        COUNT_IF(is_valid AND is_fake = 1) AS fake_count
    FROM filteredTokens ft
    GROUP BY ft.wallet
),
-- balance_filtered AS (
--     SELECT address, sol_balance
--     FROM solana_utils.latest_balances
--     WHERE sol_balance >= (SELECT min_balance FROM constants)
-- ),
results AS (
    SELECT
        wi.wallet,
        token_count,
        bonding_count,
        meteora_count,
        pump_count,
        launchlab_count,
        count,
        fake_count AS scam,
        meteora_valid_count,
        pump_valid_count,
        launchlab_valid_count,
        mig_count,
        ft.first_trade_solana AS first_trade,
        last_trade,
        CASE WHEN count > 0 THEN mig_time / count ELSE 0 END AS avg_mig_time,
        CASE WHEN count > 0 THEN rise_rise * 100.0 / count ELSE 0 END AS rise_cond,
        CASE WHEN count > 0 THEN rise_rise_filter * 100.0 / count ELSE 0 END AS rise_cond_met,
        CASE WHEN count > 0 THEN rise_2x * 100.0 / count ELSE 0 END AS rise_2x,
        CASE WHEN rise_2x > 0 THEN rise_2x_time / rise_2x ELSE 0 END AS r_2x_time,
        CASE WHEN count > 0 THEN rise_3x * 100.0 / count ELSE 0 END AS rise_3x,
        CASE WHEN rise_3x > 0 THEN rise_3x_time / rise_3x ELSE 0 END AS r_3x_time,
        CASE WHEN count > 0 THEN rise_5x * 100.0 / count ELSE 0 END AS rise_5x,
        CASE WHEN rise_5x > 0 THEN rise_5x_time / rise_5x ELSE 0 END AS r_5x_time,
        CASE WHEN count > 0 THEN pnl_2x * 100.0 / count ELSE 0 END AS pnl_2x,   
        CASE WHEN count > 0 THEN pnl_3x * 100.0/ count ELSE 0 END AS pnl_3x,
        CASE WHEN count > 0 THEN bundle_count * 100.0 / count ELSE 0 END AS bundle_ratio,
        CASE WHEN count > 0 THEN mig_count * 100.0 / count ELSE 0 END AS mig_ratio,
        CASE WHEN count > 0 THEN pnl_1x * 100.0 / count ELSE 0 END AS win_rate,
        totalProfit,
        buy_sol,
        sell_sol,
        totalpnl,
        pnl_log,
        rise_log,
        creator_count,
        CASE WHEN count > 0 THEN creator_count * 100.0 / count ELSE 0 END AS creator_ratio,
        CASE WHEN token_count > 0 THEN fake_count * 100.0 / token_count ELSE 0 END AS scam_ratio
    FROM walletInfo wi
    -- INNER JOIN balance_filtered bf ON wi.wallet = bf.address
    LEFT JOIN LATERAL (
        SELECT MIN(block_time) AS first_trade_solana
        FROM dex_solana.trades
        WHERE block_time >= (NOW() - INTERVAL '20' day) AND trader_id = wi.wallet
    ) ft ON TRUE
)
SELECT
    r.*,
    ROW_NUMBER() OVER (ORDER BY r.totalpnl DESC) AS row_num
FROM results r
WHERE 
    r.count >= 2
    AND r.count < 5
    And r.token_count < 15
    AND r.scam < 1
    AND r.creator_count < 2
    AND r.rise_2x > 25
    AND r.rise_3x > 10
    -- AND r.hold_rise_2x > 50
    -- AND r.first_trade >= TIMESTAMP '2025-09-20'
ORDER BY r.rise_cond_met DESC