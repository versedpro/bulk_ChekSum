WITH
constants AS (
    SELECT
        TIMESTAMP '2026-03-19' AS startDate,
        0 AS min_buy_mc,
        16 AS max_buy_mc,
        0 AS min_token_age,
        9999999999999999 AS max_token_age,
        0.1 AS min_first_buy,
        100 AS max_first_buy,
        0.1 AS min_total_buy,
        100 AS max_total_buy,
        
        2.5 AS rise_filter_last_resort,         -- last resort for rise filter
        600 AS rise_filter_time_last_resort,    -- last resort for rise cond filter
        50 AS dump_percent_last_resort,

        0.3 AS min_balance,
        true AS include_pump,
        true AS include_launchlab,
        true AS include_meteora,
        1 AS bonding_selection_mode, -- 1: only bonding buy, 2: only after-bonding buy, 3: both
        1 AS min_last_resort_count,
        1 AS min_filtered_tokens,
        20 AS max_filtered_tokens,
        1 AS min_all_tokens,
        20 AS max_all_tokens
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
    WHERE swap_type = 'buy' AND sol_amount >= 0.2 AND sol_amount <= 2
    GROUP BY token, block_slot
),
trades_for_ath AS (
    SELECT * FROM trades_for_ath_temp  WHERE rn % 20 = 1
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
    WHERE evt_block_time >= (NOW() - INTERVAL '10' day)
        
    UNION ALL

    SELECT 
        account_base_mint AS token,
        call_block_time AS mig_block_time,
        call_block_slot AS mig_block_slot
    FROM raydium_solana.raydium_launchpad_call_migrate_to_cpswap
    WHERE call_block_time >= (NOW() - INTERVAL '10' day)

    UNION ALL

    SELECT 
        account_base_mint AS token,
        call_block_time AS mig_block_time,
        call_block_slot AS mig_block_slot
    FROM meteora_solana.dynamic_bonding_curve_call_migration_damm_v2 
    WHERE call_block_time >= (NOW() - INTERVAL '10' day)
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
            WHEN fvs.valid_sell_time IS NULL THEN a.firstTradeTime + interval '20' minute
            ELSE LEAST(fvs.valid_sell_time, a.firstTradeTime + interval '20' minute)
        END AS valid_calc_time,
        DATE_DIFF('second', a.firstTradeTime, COALESCE(fvs.valid_sell_time, a.firstTradeTime + interval '20' minute)) AS hold_time
    FROM agg a
    LEFT JOIN first_valid_sell fvs
        ON a.wallet = fvs.wallet AND a.token = fvs.token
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
        ta.valid_calc_time,
        ta.valid_sell_time,
        ta.valid_buy_sol,
        ta.valid_sell_sol,
        (ta.min_sell_time - ta.min_buy_time) AS deltaTimeForBS,
        CASE WHEN ta.total_buy_sol > 0 THEN ta.total_sell_sol / ta.total_buy_sol ELSE 0 END AS pnl,
        CASE WHEN ta.valid_buy_sol > 0 THEN ta.valid_sell_sol / ta.valid_buy_sol ELSE 0 END AS hold_pnl,
        ta.hold_time,
        CASE WHEN fb.buy_mc > 0 AND tbs.next_open_mc > fb.buy_mc THEN tbs.next_open_mc / fb.buy_mc ELSE 1 END AS buy_rise,
        fb.buy_mc AS first_buy_mc,
        fb.buy_block_time AS first_buy_time,
        fb.project AS first_buy_project,
        fb.buy_sol AS first_buy_sol,
        COALESCE(tath.ath_mc, fb.buy_mc) AS ath_mc,
        CASE WHEN fb.buy_mc > 0 THEN COALESCE(tath.ath_mc, fb.buy_mc) / fb.buy_mc ELSE 1 END AS max_rise,
        CASE WHEN fb.buy_block_slot < COALESCE(tath.ath_block_slot, 0) THEN 1 ELSE 0 END AS is_buy_before_ath,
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
    LEFT JOIN dune.nezha_family.result_token_creators c ON ta.token = c.token
    LEFT JOIN dune.nezha_family.result_token_blacklist fake ON ta.token = fake.token
    LEFT JOIN trades_by_slot tbs ON ta.token = tbs.token AND ta.firstTradeSlot = tbs.block_slot
),
initialTradeTokens AS (
    SELECT *
    FROM initialTradeTokens_temp
    WHERE rn = 1
),
candidateTokens AS (
    SELECT
        it.*
    FROM initialTradeTokens it
    CROSS JOIN constants c
    WHERE 
        it.first_buy_mc >= c.min_buy_mc AND it.first_buy_mc <= c.max_buy_mc AND
        it.token_age >= c.min_token_age AND it.token_age <= c.max_token_age AND
        (
            (c.bonding_selection_mode = 1 AND it.first_buy_project IN ('pump', 'launchlab', 'meteoradbc')) OR 
            (c.bonding_selection_mode = 2 AND it.first_buy_project NOT IN ('pump', 'launchlab', 'meteoradbc')) OR
            c.bonding_selection_mode = 3
        ) AND
        (
            (c.include_pump AND it.first_buy_project IN ('pump', 'pump-mig')) OR
            (c.include_launchlab AND it.first_buy_project IN ('launchlab', 'launchlab-mig')) OR
            (c.include_meteora AND it.first_buy_project IN ('meteoradbc', 'meteora-mig'))
        ) AND
        it.first_buy_sol >= c.min_first_buy AND it.first_buy_sol <= c.max_first_buy AND
        it.total_buy_sol >= c.min_total_buy AND it.total_buy_sol <= c.max_total_buy AND
        it.total_buy_token >= it.total_sell_token - 1
),
first_rise AS (
    SELECT
        itt.token,
        itt.wallet,
        MIN(CASE WHEN t.mc >= 2 * itt.first_buy_mc THEN t.block_time END) AS first_2x_block_time,
        MIN(CASE WHEN t.mc >= 2.5 * itt.first_buy_mc THEN t.block_time END) AS first_2_5x_block_time,
        MIN(CASE WHEN t.mc >= 3 * itt.first_buy_mc THEN t.block_time END) AS first_3x_block_time,
        MIN(CASE WHEN t.mc >= 3.5 * itt.first_buy_mc THEN t.block_time END) AS first_3_5x_block_time,
        MIN(CASE WHEN t.mc >= 4 * itt.first_buy_mc THEN t.block_time END) AS first_4x_block_time,
        MIN(CASE WHEN t.mc >= 4.5 * itt.first_buy_mc THEN t.block_time END) AS first_4_5x_block_time,
        MIN(CASE WHEN t.mc >= 5 * itt.first_buy_mc THEN t.block_time END) AS first_5x_block_time,
        MIN(CASE WHEN t.mc >= 5.5 * itt.first_buy_mc THEN t.block_time END) AS first_5_5x_block_time,
        MIN(CASE WHEN t.mc >= 6 * itt.first_buy_mc THEN t.block_time END) AS first_6x_block_time,

        MIN(CASE WHEN t.mc >= itt.first_buy_mc * (SELECT rise_filter_last_resort FROM constants) THEN t.block_time END) AS last_resort_rise_block_time,
        
        MIN(CASE WHEN t.mc <= itt.first_buy_mc * 0.8 THEN t.block_time END) AS first_20_dump_block_time,
        MIN(CASE WHEN t.mc <= itt.first_buy_mc * 0.75 THEN t.block_time END) AS first_25_dump_block_time,
        MIN(CASE WHEN t.mc <= itt.first_buy_mc * 0.7 THEN t.block_time END) AS first_30_dump_block_time,
        MIN(CASE WHEN t.mc <= itt.first_buy_mc * 0.65 THEN t.block_time END) AS first_35_dump_block_time,
        MIN(CASE WHEN t.mc <= itt.first_buy_mc * 0.6 THEN t.block_time END) AS first_40_dump_block_time,
        MIN(CASE WHEN t.mc <= itt.first_buy_mc * 0.55 THEN t.block_time END) AS first_45_dump_block_time,
        MIN(CASE WHEN t.mc <= itt.first_buy_mc * 0.5 THEN t.block_time END) AS first_50_dump_block_time,
        MIN(CASE WHEN t.mc <= itt.first_buy_mc * 0.45 THEN t.block_time END) AS first_55_dump_block_time,
        MIN(CASE WHEN t.mc <= itt.first_buy_mc * 0.4 THEN t.block_time END) AS first_60_dump_block_time,

        MIN(CASE WHEN t.mc <= itt.first_buy_mc * (1 - (SELECT dump_percent_last_resort FROM constants) / 100) THEN t.block_time END) AS last_resort_dump_block_time
    FROM candidateTokens itt
    JOIN trades_for_ath t ON t.token = itt.token AND t.block_time > itt.firstTradeTime AND t.block_time < itt.firstTradeTime + INTERVAL '15' minute
    GROUP BY itt.token, itt.wallet
),
valid_rise AS (
    SELECT
        itt.token,
        itt.wallet,
        MAX(t.mc) AS max_mc
    FROM candidateTokens itt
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
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_2_5x_block_time), -1) AS first_2_5x_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_3x_block_time), -1) AS first_3x_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_3_5x_block_time), -1) AS first_3_5x_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_4x_block_time), -1) AS first_4x_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_4_5x_block_time), -1) AS first_4_5x_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_5x_block_time), -1) AS first_5x_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_5_5x_block_time), -1) AS first_5_5x_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_6x_block_time), -1) AS first_6x_duration,
        
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_20_dump_block_time), -1) AS first_20_dump_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_25_dump_block_time), -1) AS first_25_dump_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_30_dump_block_time), -1) AS first_30_dump_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_35_dump_block_time), -1) AS first_35_dump_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_40_dump_block_time), -1) AS first_40_dump_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_45_dump_block_time), -1) AS first_45_dump_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_50_dump_block_time), -1) AS first_50_dump_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_55_dump_block_time), -1) AS first_55_dump_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.first_60_dump_block_time), -1) AS first_60_dump_duration,
        
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.last_resort_rise_block_time), -1) AS last_resort_rise_duration,
        COALESCE(DATE_DIFF('second', itt.firstTradeTime, fx.last_resort_dump_block_time), -1) AS last_resort_dump_duration,

        COALESCE(DATE_DIFF('second', itt.firstTradeTime, itt.valid_sell_time), -1) AS valid_sell_duration,
        COALESCE(vr.max_mc, itt.first_buy_mc) AS valid_ath,
        CASE WHEN itt.first_buy_mc > 0 THEN COALESCE(vr.max_mc, itt.first_buy_mc) / itt.first_buy_mc ELSE 1 END AS valid_rise
    FROM initialTradeTokens itt
    LEFT JOIN first_rise fx ON itt.token = fx.token AND itt.wallet = fx.wallet
    LEFT JOIN valid_rise vr ON itt.token = vr.token AND itt.wallet = vr.wallet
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
        ) AS is_valid,
        CASE 
            WHEN last_resort_rise_duration != -1 
                 AND last_resort_rise_duration < (SELECT rise_filter_time_last_resort FROM constants) 
                 AND (last_resort_dump_duration = -1 OR last_resort_dump_duration > last_resort_rise_duration)
            THEN 1 ELSE 0 
        END AS is_last_resort_cond_met
    FROM initialWithRiseDuration it
    CROSS JOIN constants c
    WHERE total_buy_token >= total_sell_token - 1
),
wallet_stats AS (
    SELECT
        wallet,
        COUNT_IF(is_valid AND is_last_resort_cond_met = 1) AS wallet_last_resort_count,
        COUNT_IF(is_valid) AS wallet_filtered_tokens,
        COUNT(*) AS wallet_all_tokens
    FROM filteredTokens
    GROUP BY wallet
),
finalTokens AS (
    SELECT
        ft.*,
        ws.wallet_last_resort_count,
        ws.wallet_filtered_tokens,
        ws.wallet_all_tokens
    FROM filteredTokens ft
    JOIN wallet_stats ws ON ft.wallet = ws.wallet
    WHERE ws.wallet_last_resort_count >= (SELECT min_last_resort_count FROM constants)
      AND ws.wallet_filtered_tokens >= (SELECT min_filtered_tokens FROM constants)
      AND ws.wallet_filtered_tokens <= (SELECT max_filtered_tokens FROM constants)
      AND ws.wallet_all_tokens >= (SELECT min_all_tokens FROM constants)
      AND ws.wallet_all_tokens <= (SELECT max_all_tokens FROM constants)
      AND ft.first_buy_mc >= 1
      AND is_finite(ft.first_buy_mc)
),
balance_filtered AS (
    SELECT address, sol_balance
    FROM solana_utils.latest_balances
    WHERE sol_balance >= (SELECT min_balance FROM constants)
),
walletInfo AS (
    SELECT
        ft.wallet,
        ARRAY_AGG(
            CAST(
                CAST(
                    ROW(
                        ft.token,
                        ft.wallet,
                        COALESCE(ft.tokenProfit, 0),
                        COALESCE(ft.hold_time, 0),
                        COALESCE(ft.pnl, 0),
                        COALESCE(ft.hold_pnl, 0),
                        CASE WHEN is_finite(ft.buy_rise) THEN ft.buy_rise ELSE 1 END,
                        COALESCE(ft.first_buy_mc, 0),
                        COALESCE(ft.first_buy_time, TIMESTAMP '1970-01-01 00:00:00'),
                        ft.first_buy_project,
                        COALESCE(ft.first_buy_sol, 0),
                        CASE WHEN is_finite(ft.ath_mc) THEN ft.ath_mc ELSE ft.first_buy_mc END,
                        CASE WHEN ft.is_buy_before_ath = 0 THEN (CASE WHEN is_finite(ft.valid_rise) THEN ft.valid_rise ELSE 1 END) WHEN is_finite(ft.max_rise) THEN ft.max_rise ELSE 1 END,
                        COALESCE(ft.is_mig, 0),
                        COALESCE(ft.is_bundle, 0),
                        COALESCE(ft.token_age, 0),
                        COALESCE(ft.mig_time, 0),
                        COALESCE(ft.is_creator, 0),
                        COALESCE(ft.is_fake, 0),
                        COALESCE(ft.first_2x_duration, -1),
                        COALESCE(ft.first_2_5x_duration, -1),
                        COALESCE(ft.first_3x_duration, -1),
                        COALESCE(ft.first_3_5x_duration, -1),
                        COALESCE(ft.first_4x_duration, -1),
                        COALESCE(ft.first_4_5x_duration, -1),
                        COALESCE(ft.first_5x_duration, -1),
                        COALESCE(ft.first_5_5x_duration, -1),
                        COALESCE(ft.first_6x_duration, -1),
                        COALESCE(ft.first_20_dump_duration, -1),
                        COALESCE(ft.first_25_dump_duration, -1),
                        COALESCE(ft.first_30_dump_duration, -1),
                        COALESCE(ft.first_35_dump_duration, -1),
                        COALESCE(ft.first_40_dump_duration, -1),
                        COALESCE(ft.first_45_dump_duration, -1),
                        COALESCE(ft.first_50_dump_duration, -1),
                        COALESCE(ft.first_55_dump_duration, -1),
                        COALESCE(ft.first_60_dump_duration, -1),
                        COALESCE(ft.last_resort_rise_duration, -1),
                        COALESCE(ft.last_resort_dump_duration, -1),
                        COALESCE(ft.valid_sell_duration, -1),
                        COALESCE(ft.valid_ath, 0),
                        CASE WHEN is_finite(ft.valid_rise) THEN ft.valid_rise ELSE 1 END,
                        COALESCE(ft.is_last_resort_cond_met, 0)
                    ) AS ROW(
                        token VARCHAR,
                        wallet VARCHAR,
                        tokenProfit DOUBLE,
                        hold_time BIGINT,
                        pnl DOUBLE,
                        hold_pnl DOUBLE,
                        buy_rise DOUBLE,
                        first_buy_mc DOUBLE,
                        first_buy_time TIMESTAMP,
                        first_buy_project VARCHAR,
                        first_buy_sol DOUBLE,
                        ath_mc DOUBLE,
                        max_rise DOUBLE,
                        is_mig INTEGER,
                        is_bundle INTEGER,
                        token_age BIGINT,
                        mig_time BIGINT,
                        is_creator INTEGER,
                        is_fake INTEGER,
                        first_2x_duration BIGINT,
                        first_2_5x_duration BIGINT,
                        first_3x_duration BIGINT,
                        first_3_5x_duration BIGINT,
                        first_4x_duration BIGINT,
                        first_4_5x_duration BIGINT,
                        first_5x_duration BIGINT,
                        first_5_5x_duration BIGINT,
                        first_6x_duration BIGINT,
                        first_20_dump_duration BIGINT,
                        first_25_dump_duration BIGINT,
                        first_30_dump_duration BIGINT,
                        first_35_dump_duration BIGINT,
                        first_40_dump_duration BIGINT,
                        first_45_dump_duration BIGINT,
                        first_50_dump_duration BIGINT,
                        first_55_dump_duration BIGINT,
                        first_60_dump_duration BIGINT,
                        last_resort_rise_duration BIGINT,
                        last_resort_dump_duration BIGINT,
                        valid_sell_duration BIGINT,
                        valid_ath DOUBLE,
                        valid_rise DOUBLE,
                        is_last_resort_cond_met INTEGER
                    )
                ) AS JSON
            )
        ) AS trades_info_json
    FROM finalTokens ft
    INNER JOIN balance_filtered bf ON ft.wallet = bf.address
    WHERE ft.is_valid = true
    GROUP BY ft.wallet
), 
results AS (
    SELECT
        wi.wallet,
        json_format(CAST(wi.trades_info_json AS JSON)) AS token_details_json

    FROM walletInfo wi
)
SELECT result.wallet, result.token_details_json
FROM results result
