WITH
constants AS (
    SELECT
        (NOW() - INTERVAL '1' day) AS startDate,
        -------------------Bloom Filters-------------------
        0 AS min_buy_mc,
        15 AS max_buy_mc,
        0 AS min_token_age,
        60 AS max_token_age,
        0.1 AS min_first_buy,
        100 AS max_first_buy,
        -------------------------------------------------------------
        3 AS rise_filter,
        0 * INTERVAL '1' second AS rise_filter_min_time,
        300 * INTERVAL '1' second AS rise_filter_max_time,

        30 AS dump_percent,
        30 AS dump_limit_time,

        10 * INTERVAL '1' minute AS monitor_time,  -- works for hold_rise and rise calculation
        3 AS monitor_interval,  -- seconds
        --------------------Platforms----------------------
        true AS include_pump,
        false AS include_mayhem,
        true AS include_launchlab,
        true AS include_meteora,
        1 AS bonding_selection_mode, -- 1: only bonding buy, 2: only after-bonding buy, 3: both
        ---------------------------------------------------
        true AS calc_hold_rise,
        true AS calc_rise,
        true AS calc_rise_cond
),
trades AS (
    WITH mayhem_tokens AS (
        SELECT token
        FROM dune.nezha_family.result_token_creators
        WHERE project = 'pump-mayhem'
    ),
    filtered_trades AS (
        SELECT
            t.*,
            (
                t.token_bought_mint_address IN (SELECT token FROM mayhem_tokens)
                OR t.token_sold_mint_address IN (SELECT token FROM mayhem_tokens)
            ) AS has_mayhem_token
        FROM dex_solana.trades t
        WHERE 
            t.block_time >= (SELECT startDate FROM constants)
            AND t.token_bought_mint_address != 'Es9vMFrzaCERmJfrF4H2FYD4KCoNkY11McCe8BenwNYB'
            AND t.token_sold_mint_address != 'EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v'
            AND (
                ((SELECT include_pump FROM constants) AND (t.project = 'pumpdotfun' OR t.project = 'pumpswap'))
                OR
                ((SELECT include_mayhem FROM constants) AND (t.project = 'pumpdotfun' OR t.project = 'pumpswap'))
                OR
                ((SELECT include_launchlab FROM constants) AND (t.project = 'raydium_launchlab' OR (t.project = 'raydium' AND t.version = 5)))
                OR
                ((SELECT include_meteora FROM constants) AND (t.project = 'meteora' AND t.version IN (3, 4)))
            )
    ),
    temp_trades AS (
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
            to_unixtime(block_time) - to_unixtime(block_time) % ci.monitor_interval AS block_time_unix,
            block_slot,
            amount_usd,
            CASE
                WHEN project = 'pumpdotfun' AND has_mayhem_token THEN 'pump-mayhem'
                WHEN project = 'pumpdotfun' THEN 'pump'
                WHEN project = 'pumpswap' THEN 'pump-mig'
                WHEN project = 'raydium_launchlab' THEN 'launchlab'
                WHEN project = 'raydium' THEN 'launchlab-mig'
                WHEN project = 'meteora' AND version = 3 THEN 'meteora-mig'
                WHEN project = 'meteora' AND version = 4 THEN 'meteoradbc'
            END AS project,
            tx_index,
            tx_id
        FROM
            filtered_trades
        CROSS JOIN constants AS ci
    )
    SELECT
        t.token,
        t.wallet,
        t.swap_type,
        t.sol_amount,
        t.token_amount,
        CASE 
            WHEN t.mc IS NULL THEN
                (CASE
                    WHEN t.sol_amount IS NOT NULL AND t.token_amount IS NOT NULL 
                        THEN CAST(t.sol_amount * 84 * pow(10, 3) / t.token_amount AS DOUBLE)
                    ELSE 
                        (
                            CASE
                                WHEN t.project = 'pump' THEN
                                    CAST(pump_event.sol_amount * 84 * pow(10, 3) / pump_event.token_amount AS DOUBLE)
                                WHEN t.project = 'pump-mig' AND t.swap_type = 'buy' THEN
                                    CAST(pump_mig_buy_event.quote_amount_in * 84 * pow(10, 3) / pump_mig_buy_event.base_amount_out AS DOUBLE)
                                WHEN t.project = 'pump-mig' AND t.swap_type = 'sell' THEN
                                    CAST(pump_mig_sell_event.quote_amount_out * 84 * pow(10, 3) / pump_mig_sell_event.base_amount_in AS DOUBLE)
                                ELSE NULL
                            END
                        )
                END)
            ELSE t.mc
        END AS mc,
        CASE WHEN t.mc IS NULL THEN 1 ELSE 0 END AS mc_check,
        t.block_time,
        t.block_time_unix,
        t.block_slot,
        t.amount_usd,
        t.project,
        t.tx_index,
        t.tx_id
    FROM
        temp_trades t
    LEFT JOIN pumpdotfun_solana.pump_evt_tradeevent pump_event
        ON pump_event.evt_block_time >= (SELECT startDate FROM constants) AND t.tx_id = pump_event.evt_tx_id
    LEFT JOIN pumpdotfun_solana.pump_amm_evt_buyevent pump_mig_buy_event
        ON pump_mig_buy_event.evt_block_time >= (SELECT startDate FROM constants) AND t.tx_id = pump_mig_buy_event.evt_tx_id
    LEFT JOIN pumpdotfun_solana.pump_amm_evt_sellevent pump_mig_sell_event
        ON pump_mig_sell_event.evt_block_time >= (SELECT startDate FROM constants) AND t.tx_id = pump_mig_sell_event.evt_tx_id
),
trades_for_ath_temp AS (
    SELECT 
        token, 
        MIN_BY(mc, block_time) AS mc, 
        MIN(block_time) AS block_time
    FROM trades
    CROSS JOIN constants AS ci
    GROUP BY token, block_time_unix
),
trades_for_ath AS (
    SELECT 
        token,
        mc,
        block_time
    FROM (
        SELECT
            token,
            mc,
            block_time,
            LAG(mc) OVER (PARTITION BY token ORDER BY block_time ASC) AS prev_mc
        FROM trades_for_ath_temp
    ) t
    WHERE 
        prev_mc IS NULL -- keep first entry
        OR mc < prev_mc * 0.93
        OR mc > prev_mc * 1.07
        OR mc - prev_mc > 2
        OR prev_mc - mc > 2
),
tokens_ath AS (
    SELECT
        token,
        mc AS ath_mc,
        block_time AS ath_block_time
    FROM (
        SELECT
            token,
            mc,
            block_time,
            ROW_NUMBER() OVER (PARTITION BY token ORDER BY mc DESC) AS rn
        FROM trades_for_ath
    ) t
    WHERE rn = 1
),
trades_by_slot_base AS (
    SELECT
        token,
        block_slot,
        FIRST_VALUE(mc) OVER w AS open_mc,
        LAST_VALUE(mc) OVER w AS close_mc
    FROM (
        SELECT
            token,
            block_slot,
            mc,
            tx_index,
            ROW_NUMBER() OVER (PARTITION BY token, block_slot ORDER BY tx_index ASC) AS rn_asc,
            ROW_NUMBER() OVER (PARTITION BY token, block_slot ORDER BY tx_index DESC) AS rn_desc
        FROM trades
    ) t
    WHERE rn_asc = 1 OR rn_desc = 1
    WINDOW w AS (PARTITION BY token, block_slot ORDER BY tx_index ASC
                 ROWS BETWEEN UNBOUNDED PRECEDING AND UNBOUNDED FOLLOWING)
),
trades_by_slot AS (
    SELECT
        tbs.token,
        tbs.block_slot,
        tbs.open_mc,
        tbs.close_mc,
        LEAD(tbs.open_mc) OVER (PARTITION BY tbs.token ORDER BY tbs.block_slot) AS next_open_mc,
        LEAD(tbs.close_mc) OVER (PARTITION BY tbs.token ORDER BY tbs.block_slot) AS next_close_mc
    FROM (
        SELECT DISTINCT token, block_slot, open_mc, close_mc
        FROM trades_by_slot_base
    ) tbs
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
first_buy_mc_temp AS (
    SELECT
        t.wallet,
        t.token,
        t.mc AS buy_mc,
        t.sol_amount AS buy_sol,
        t.project,
        t.block_time AS buy_block_time,
        t.block_slot AS buy_block_slot,
        CASE WHEN c.dev = t.wallet THEN true ELSE false END AS is_creator,
        date_diff('second', COALESCE(c.block_time, (NOW() - INTERVAL '20' day)), t.block_time) AS token_age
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
    LEFT JOIN (
        SELECT token, block_time, dev FROM dune.nezha_family.result_token_creators
    ) c ON t.token = c.token
    WHERE rn = 1
),
first_buy_mc AS (
    SELECT 
        fbmt.*,
        (
            fbmt.buy_mc >= ci.min_buy_mc AND fbmt.buy_mc <= ci.max_buy_mc AND
            fbmt.token_age >= ci.min_token_age AND fbmt.token_age <= ci.max_token_age AND
            (
                (ci.bonding_selection_mode = 1 AND fbmt.project IN ('pump', 'launchlab', 'meteoradbc', 'pump-mayhem')) OR 
                (ci.bonding_selection_mode = 2 AND fbmt.project NOT IN ('pump', 'launchlab', 'meteoradbc', 'pump-mayhem')) OR
                ci.bonding_selection_mode = 3
            ) AND
            (
                (ci.include_pump AND fbmt.project IN ('pump', 'pump-mig')) OR
                (ci.include_launchlab AND fbmt.project IN ('launchlab', 'launchlab-mig')) OR
                (ci.include_meteora AND fbmt.project IN ('meteoradbc', 'meteora-mig')) OR
                (ci.include_mayhem AND fbmt.project = 'pump-mayhem')
            ) AND
            fbmt.buy_sol >= ci.min_first_buy AND fbmt.buy_sol <= ci.max_first_buy
        ) AS is_valid
    FROM first_buy_mc_temp fbmt
    CROSS JOIN constants AS ci
),
trade_aggregates AS (
    WITH ordered_trades AS (
        SELECT
            t.wallet,
            t.token,
            t.swap_type,
            t.token_amount,
            t.sol_amount,
            t.block_time,
            t.block_slot,
            -- Cumulative sum of buy and sell token_amounts, ordered by block_slot
            SUM(CASE WHEN t.swap_type = 'buy' THEN t.token_amount ELSE 0 END) OVER (PARTITION BY t.wallet, t.token ORDER BY t.block_slot ASC ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS cum_buy_token,
            SUM(CASE WHEN t.swap_type = 'sell' THEN t.token_amount ELSE 0 END) OVER (PARTITION BY t.wallet, t.token ORDER BY t.block_slot ASC ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS cum_sell_token,
            -- Cumulative sum of buy and sell sol_amounts, ordered by block_slot
            SUM(CASE WHEN t.swap_type = 'buy' THEN t.sol_amount ELSE 0 END) OVER (PARTITION BY t.wallet, t.token ORDER BY t.block_slot ASC ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS cum_buy_sol,
            SUM(CASE WHEN t.swap_type = 'sell' THEN t.sol_amount ELSE 0 END) OVER (PARTITION BY t.wallet, t.token ORDER BY t.block_slot ASC ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS cum_sell_sol
        FROM trades t
        LEFT JOIN first_buy_mc fb ON t.wallet = fb.wallet AND t.token = fb.token
        WHERE (SELECT calc_hold_rise FROM constants) = true AND fb.is_valid = true
    ),
    valid_sell_points AS (
        SELECT
            wallet,
            token,
            block_time AS valid_sell_time,
            cum_buy_sol AS valid_buy_sol,
            cum_sell_sol AS valid_sell_sol,
            block_slot,
            ROW_NUMBER() OVER (PARTITION BY wallet, token ORDER BY block_slot ASC) AS rn,
            -- Find the first point where cumulative buy token = cumulative sell token
            CASE 
                WHEN cum_sell_token >= cum_buy_token * 0.95 AND cum_buy_token > 0 AND cum_sell_token < cum_buy_token * 1.05THEN
                    ROW_NUMBER() OVER (
                        PARTITION BY wallet, token
                        ORDER BY block_slot ASC
                    )
                ELSE NULL
            END AS match_rn
        FROM ordered_trades
    ),
    ranked_valid_sell AS (
        SELECT
            wallet,
            token,
            valid_sell_time,
            valid_buy_sol,
            valid_sell_sol,
            ROW_NUMBER() OVER (
                PARTITION BY wallet, token
                ORDER BY valid_sell_time
            ) AS rn
        FROM valid_sell_points
        WHERE match_rn > 0
    ),
    first_valid_sell AS (
        SELECT
            wallet,
            token,
            valid_sell_time,
            valid_buy_sol,
            valid_sell_sol
        FROM ranked_valid_sell
        WHERE rn = 1
    ),
    agg AS (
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
            MIN(t.block_time) AS firstTradeTime,
            MIN(t.block_slot) AS firstTradeSlot
        FROM trades t
        GROUP BY t.wallet, t.token
    )
    SELECT
        a.*,
        fvs.valid_buy_sol,
        fvs.valid_sell_sol,
        fvs.valid_sell_time,
        CASE 
            WHEN (SELECT calc_hold_rise FROM constants) = false THEN a.firstTradeTime
            WHEN fvs.valid_sell_time IS NULL THEN a.firstTradeTime + ci.monitor_time
            ELSE LEAST(fvs.valid_sell_time, a.firstTradeTime + ci.monitor_time)
        END AS valid_calc_time,
        DATE_DIFF('second', a.firstTradeTime, fvs.valid_sell_time) AS hold_time
    FROM agg a
    CROSS JOIN constants AS ci
    LEFT JOIN first_valid_sell fvs
        ON a.wallet = fvs.wallet AND a.token = fvs.token
),
-- Optimized: Pre-aggregate/join most lookups per-token, then only join to wallet where required; use LATERAL for token-specific joins; filter early; reduce rows in subqueries.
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
        ta.valid_calc_time,
        ta.valid_sell_time,
        ta.valid_buy_sol,
        ta.valid_sell_sol,
        (ta.min_sell_time - ta.min_buy_time) AS deltaTimeForBS,
        CASE WHEN ta.total_buy_sol > 0 THEN ta.total_sell_sol / ta.total_buy_sol ELSE 0 END AS pnl,
        CASE WHEN ta.valid_buy_sol > 0 THEN ta.valid_sell_sol / ta.valid_buy_sol ELSE 0 END AS hold_pnl,
        ta.hold_time,
        CASE WHEN tbs.next_open_mc > fb.buy_mc THEN tbs.next_open_mc / fb.buy_mc ELSE 1 END AS buy_rise,
        fb.buy_mc AS first_buy_mc,
        fb.is_valid,
        fb.is_creator,
        fb.token_age,
        fb.project AS first_buy_project,
        fb.buy_sol AS first_buy_sol,
        COALESCE(tath.ath_mc, fb.buy_mc) AS ath_mc,
        COALESCE(tath.ath_mc, fb.buy_mc) / fb.buy_mc AS max_rise,
        CASE WHEN fb.buy_block_slot < COALESCE(m.mig_block_slot, 0) THEN 1 ELSE 0 END AS is_mig,
        CASE WHEN fb.buy_block_slot >= COALESCE(m.mig_block_slot, 0) - 2 AND COALESCE(m.mig_block_slot, 0) > 0 THEN 1 ELSE 0 END AS is_bundle,
        fb.buy_block_slot,
        COALESCE(m.mig_block_slot, 0) AS mig_block_slot,
        date_diff('second', fb.buy_block_time, m.mig_block_time) AS mig_time,
        CASE WHEN fake.token IS NOT NULL THEN true ELSE false END AS is_fake,
        ROW_NUMBER() OVER (
            PARTITION BY ta.wallet, ta.token 
            ORDER BY ta.firstTradeTime
        ) AS rn
    FROM trade_aggregates ta
    LEFT JOIN (
        SELECT
            fb1.wallet,
            fb1.token,
            fb1.buy_mc,
            fb1.project,
            fb1.buy_sol,
            fb1.buy_block_slot,
            fb1.buy_block_time,
            fb1.is_valid,
            fb1.is_creator,
            fb1.token_age
        FROM first_buy_mc fb1
    ) fb ON ta.wallet = fb.wallet AND ta.token = fb.token
    LEFT JOIN (
        SELECT
            token,
            MAX(ath_mc) AS ath_mc
        FROM tokens_ath
        GROUP BY token
    ) tath ON ta.token = tath.token
    LEFT JOIN (
        SELECT
            token,
            MIN(mig_block_slot) AS mig_block_slot,
            MIN(mig_block_time) AS mig_block_time
        FROM migrations
        GROUP BY token
    ) m ON ta.token = m.token
    LEFT JOIN (
        SELECT token FROM dune.nezha_family.result_token_blacklist
    ) fake ON ta.token = fake.token
    LEFT JOIN (
        SELECT 
            tbs2.token,
            tbs2.block_slot,
            tbs2.next_open_mc
        FROM trades_by_slot tbs2
    ) tbs ON tbs.token = ta.token AND tbs.block_slot = ta.firstTradeSlot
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
        MIN(CASE WHEN tf.mc >= 2 * itt.first_buy_mc THEN tf.block_time END) AS first_2x_block_time,
        MIN(CASE WHEN tf.mc >= 3 * itt.first_buy_mc THEN tf.block_time END) AS first_3x_block_time,
        MIN(CASE WHEN tf.mc >= 5 * itt.first_buy_mc THEN tf.block_time END) AS first_5x_block_time,
        MIN(CASE WHEN tf.mc <= itt.first_buy_mc * (1 - (SELECT dump_percent FROM constants) / 100) THEN tf.block_time END) AS first_dump_block_time,
        MIN(CASE WHEN tf.mc >= itt.first_buy_mc * (SELECT rise_filter FROM constants) THEN tf.block_time END) AS first_rise_block_time
    FROM initialTradeTokens itt
    CROSS JOIN constants AS ci
    JOIN LATERAL (
        SELECT
            t.block_time,
            t.mc
        FROM trades_for_ath t
        WHERE t.token = itt.token
          AND t.block_time > itt.firstTradeTime
          AND t.block_time < itt.firstTradeTime + (CASE WHEN ci.calc_rise = true AND itt.is_valid = true THEN ci.monitor_time ELSE INTERVAL '0' minute END)
    ) tf ON TRUE
    GROUP BY itt.token, itt.wallet
),
-- Optimize: use a LATERAL join to limit much earlier to only needed rows in trades_for_ath per token.
rise_cond_calc AS (
    SELECT
        itt.token,
        itt.wallet,
        MIN(CASE WHEN t.mc >= itt.first_buy_mc * (SELECT rise_filter FROM constants) THEN t.block_time END) AS first_rise_block_time
    FROM initialTradeTokens itt
    CROSS JOIN constants AS ci
    JOIN LATERAL (
        SELECT
            tf.block_time,
            tf.mc
        FROM trades_for_ath tf
        WHERE tf.token = itt.token 
          AND tf.block_time > itt.firstTradeTime + (CASE WHEN ci.calc_rise_cond = true AND itt.is_valid = true THEN ci.rise_filter_min_time ELSE INTERVAL '0' minute END)
          AND tf.block_time < itt.firstTradeTime + (CASE WHEN ci.calc_rise_cond = true AND itt.is_valid = true THEN ci.rise_filter_max_time ELSE INTERVAL '0' minute END)
    ) t ON TRUE
    GROUP BY itt.token, itt.wallet
),
valid_rise AS (
    SELECT
        itt.token,
        itt.wallet,
        MAX(t.mc) AS max_mc
    FROM initialTradeTokens itt
    -- Use a lateral join to only scan trades_for_ath for relevant tokens and time windows
    JOIN LATERAL (
        SELECT mc
        FROM trades_for_ath t
        WHERE t.token = itt.token
          AND t.block_time > itt.firstTradeTime
          AND t.block_time < itt.valid_calc_time
    ) t ON TRUE
    GROUP BY itt.token, itt.wallet
),
initialWithRiseDuration AS (
    SELECT
        itt.*,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_2x_block_time), -1) AS first_2x_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_3x_block_time), -1) AS first_3x_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_5x_block_time), -1) AS first_5x_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, rc.first_rise_block_time), -1) AS first_rise_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_dump_block_time), -1) AS first_dump_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, itt.valid_sell_time), -1) AS valid_sell_duration,
        vr.max_mc AS valid_ath,
        vr.max_mc / itt.first_buy_mc AS valid_rise
    FROM initialTradeTokens itt
    LEFT JOIN first_rise fx ON itt.token = fx.token AND itt.wallet = fx.wallet
    LEFT JOIN valid_rise vr ON itt.token = vr.token AND itt.wallet = vr.wallet
    LEFT JOIN rise_cond_calc rc ON itt.token = rc.token AND itt.wallet = rc.wallet
    WHERE itt.total_buy_token >= total_sell_token - 1
),
walletInfo AS (
    SELECT
        ft.wallet,
        COUNT(*) AS total_count,
        MIN(firstTradeTime) AS first_trade,
        MAX(firstTradeTime) AS last_trade,
        COUNT_IF(ft.is_valid) AS filtered_count,
        COUNT_IF(ft.is_fake AND ft.is_valid) AS scam_count,
        COUNT_IF(ft.is_creator AND ft.is_valid) AS creator_count,
        COUNT_IF(is_valid AND first_2x_duration >= 0) AS rise_2x_count,
        COUNT_IF(is_valid AND first_3x_duration >= 0) AS rise_3x_count,
        COUNT_IF(is_valid AND first_5x_duration >= 0) AS rise_5x_count,
        COUNT_IF(is_valid AND valid_rise >= 2) AS hold_rise_2x_count,
        COUNT_IF(is_valid AND valid_rise >= 3) AS hold_rise_3x_count,
        COUNT_IF(is_valid AND valid_rise >= 5) AS hold_rise_5x_count,
        COUNT_IF(is_valid AND first_rise_duration >= 0) AS rise_count,
        COUNT_IF(is_valid AND first_rise_duration >= 0 AND first_rise_duration * INTERVAL '1' second >= (SELECT rise_filter_min_time FROM constants) AND first_rise_duration * INTERVAL '1' second <= (SELECT rise_filter_max_time FROM constants)) AS rise_cond_count,
        ARRAY_AGG(ft.token) FILTER (WHERE ft.is_valid) AS filtered_tokens,
        ARRAY_AGG(ft.first_buy_project) FILTER (WHERE ft.is_valid) AS platforms,
        ARRAY_AGG(ft.token_age) FILTER (WHERE ft.is_valid) AS ages,
        ARRAY_AGG(ft.first_buy_mc) FILTER (WHERE ft.is_valid) AS first_buy_mcs,
        ARRAY_AGG(ft.first_buy_sol) FILTER (WHERE ft.is_valid) AS first_buy_sols,
        ARRAY_AGG(COALESCE(ft.valid_rise, 1)) FILTER (WHERE ft.is_valid) AS hold_rises,
        ARRAY_AGG(ft.pnl) FILTER (WHERE ft.is_valid) AS pnl,
        ARRAY_AGG(ft.hold_time) FILTER (WHERE ft.is_valid) AS hold_times,
        ARRAY_AGG(ft.hold_pnl) FILTER (WHERE ft.is_valid) AS hold_pnls,
        ARRAY_AGG(ft.first_2x_duration) FILTER (WHERE ft.is_valid) AS first_2x_durations,
        ARRAY_AGG(ft.first_3x_duration) FILTER (WHERE ft.is_valid) AS first_3x_durations,
        ARRAY_AGG(ft.first_5x_duration) FILTER (WHERE ft.is_valid) AS first_5x_durations,
        ARRAY_AGG(ft.first_dump_duration) FILTER (WHERE ft.is_valid) AS dump_durations,
        ARRAY_AGG(ft.first_rise_duration) FILTER (WHERE ft.is_valid) AS first_rise_cond_durations,
        ARRAY_AGG(ft.buy_rise) FILTER (WHERE ft.is_valid) AS follow_rises,
        ARRAY_AGG(COALESCE(ft.mig_time, -1)) FILTER (WHERE ft.is_valid) AS mig_times,
        ARRAY_AGG(ft.is_fake) FILTER (WHERE ft.is_valid) AS is_fake,
        ARRAY_AGG(ft.is_creator) FILTER (WHERE ft.is_valid) AS is_creator
   
    FROM initialWithRiseDuration ft
    GROUP BY ft.wallet
),
results AS (
    SELECT 
        wallet,
        total_count,
        filtered_count,
        first_trade,
        last_trade,
        scam_count,
        creator_count,
        rise_2x_count,
        rise_2x_count * 100.0 / filtered_count AS rise_2x_ratio,
        rise_3x_count,
        rise_3x_count * 100.0 / filtered_count AS rise_3x_ratio,
        rise_5x_count,
        rise_5x_count * 100.0 / filtered_count AS rise_5x_ratio,
        hold_rise_2x_count,
        hold_rise_2x_count * 100.0 / filtered_count AS hold_rise_2x_ratio,
        hold_rise_3x_count,
        hold_rise_3x_count * 100.0 / filtered_count AS hold_rise_3x_ratio,
        hold_rise_5x_count,
        hold_rise_5x_count * 100.0 / filtered_count AS hold_rise_5x_ratio,
        rise_count,
        rise_count * 100.0 / filtered_count AS rise_ratio,
        rise_cond_count,
        rise_cond_count * 100.0 / filtered_count AS rise_cond_ratio,
        json_format(CAST(filtered_tokens AS JSON)) AS filtered_tokens,
        json_format(CAST(platforms AS JSON)) AS platforms,
        json_format(CAST(ages AS JSON)) AS ages,
        json_format(CAST(first_buy_mcs AS JSON)) AS first_buy_mcs,
        json_format(CAST(first_buy_sols AS JSON)) AS first_buy_sols,
        json_format(CAST(hold_rises AS JSON)) AS hold_rises,
        json_format(CAST(pnl AS JSON)) AS pnl,
        json_format(CAST(hold_pnls AS JSON)) AS hold_pnls,
        json_format(CAST(hold_times AS JSON)) AS hold_times,
        json_format(CAST(first_2x_durations AS JSON)) AS first_2x_durations,
        json_format(CAST(first_3x_durations AS JSON)) AS first_3x_durations,
        json_format(CAST(first_5x_durations AS JSON)) AS first_5x_durations,
        json_format(CAST(dump_durations AS JSON)) AS dump_durations,
        json_format(CAST(first_rise_cond_durations AS JSON)) AS first_rise_cond_durations,
        json_format(CAST(follow_rises AS JSON)) AS follow_rises,
        json_format(CAST(mig_times AS JSON)) AS mig_times,
        json_format(CAST(is_fake AS JSON)) AS is_fake,
        json_format(CAST(is_creator AS JSON)) AS is_creator
    FROM walletInfo
)
SELECT *
FROM results
WHERE 
    total_count <= 10
    AND filtered_count >= 2 AND filtered_count <= 6
    AND scam_count <= 1
    AND creator_count <= 1
    AND rise_2x_count >= 1
    AND rise_3x_count >= 1
    -- AND rise_5x_count >= 1
    AND hold_rise_2x_count >= 1
    -- AND hold_rise_3x_count >= 1
    -- AND hold_rise_5x_count >= 1
    -- AND rise_count >= 1
    -- AND rise_cond_count >= 1