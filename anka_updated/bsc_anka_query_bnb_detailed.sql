WITH
constants AS (
    SELECT
        (NOW() - INTERVAL '7' day) AS startDate,
        -------------------Bloom Filters-------------------
        0 AS min_buy_mc,
        15 AS max_buy_mc,
        0 AS min_token_age,
        20 AS max_token_age,
        0.1 AS min_first_buy,
        100 AS max_first_buy,
        -------------------------------------------------------------
        3 AS rise_filter,
        0 * INTERVAL '1' second AS rise_filter_min_time,
        1200 * INTERVAL '1' second AS rise_filter_max_time,

        30 AS dump_percent,
        150 AS dump_limit_time,

        10 * INTERVAL '1' minute AS monitor_time,  -- works for hold_rise and rise calculation
        3 AS monitor_interval,  -- seconds
        --------------------Platforms----------------------
        true AS include_fourmeme,
        true AS include_flap,
        true AS include_binance_exclusive,
        1 AS bonding_selection_mode, -- 1: only bonding buy, 2: only after-bonding buy, 3: both
        ---------------------------------------------------
        true AS calc_hold_rise,
        true AS calc_rise,
        true AS calc_rise_cond,
        true AS calc_real_buy_point,
        ---------------------------------------------------
        0.67 AS aster_price,
        630 AS bnb_price
),

migrations AS (
    SELECT
        token,
        evt_block_time AS mig_block_time,
        evt_block_number AS mig_block_slot,
        'fourmeme-mig' AS project
    FROM 
        four_meme_multichain.tokenmanager2_evt_tradestop 
    WHERE chain = 'bnb' AND evt_block_time >= (NOW() - INTERVAL '15' day)

    UNION ALL

    SELECT 
        token,
        evt_block_time AS mig_block_time,
        evt_block_number AS mig_block_slot,
        'flap-mig' AS project
    FROM 
        flap_bnb.portal_evt_launchedtodex
    WHERE evt_block_time >= (NOW() - INTERVAL '15' day)
),
trades AS (
    WITH trades_temp AS (
        SELECT 
            fmt.token,
            fmt.evt_tx_from AS wallet,
            'buy' AS swap_type,
            CASE
                WHEN c.quote = 0x0000000000000000000000000000000000000000 THEN fmt.cost / 1e18
                WHEN c.quote = 0x000Ae314E2A2172a039B26378814C252734f556A THEN fmt.cost * (SELECT aster_price FROM constants) / (SELECT bnb_price FROM constants) / 1e18
                WHEN c.quote = 0x8d0d000ee44948fc98c9b98a4fa4921476f08b0d THEN fmt.cost / (SELECT bnb_price FROM constants) / 1e18
                WHEN c.quote = 0x55d398326f99059ff775485246999027b3197955 THEN fmt.cost / (SELECT bnb_price FROM constants) / 1e18
            END AS bnb_amount,
            fmt.amount / 1e18 AS token_amount,
            fmt.evt_block_time AS block_time,
            fmt.evt_block_number AS block_slot,
            COALESCE(fmt.evt_tx_index, 0) AS tx_index,
            'fourmeme' AS project,
            to_unixtime(fmt.evt_block_time) - to_unixtime(fmt.evt_block_time) % ci.monitor_interval AS block_time_unix
        FROM four_meme_multichain.tokenmanager2_evt_tokenpurchase fmt
        LEFT JOIN dune.jimrandazzo56.result_bsc_creator c ON c.token = fmt.token
        CROSS JOIN constants AS ci
        WHERE fmt.evt_block_time >= (SELECT startDate FROM constants) AND chain = 'bnb'

        UNION ALL

        SELECT 
            fmt.token,
            fmt.evt_tx_from AS wallet,
            'sell' AS swap_type,
            CASE
                WHEN c.quote = 0x0000000000000000000000000000000000000000 THEN fmt.cost / 1e18
                WHEN c.quote = 0x000Ae314E2A2172a039B26378814C252734f556A THEN fmt.cost * (SELECT aster_price FROM constants) / (SELECT bnb_price FROM constants) / 1e18
                WHEN c.quote = 0x8d0d000ee44948fc98c9b98a4fa4921476f08b0d THEN fmt.cost / (SELECT bnb_price FROM constants) / 1e18
                WHEN c.quote = 0x55d398326f99059ff775485246999027b3197955 THEN fmt.cost / (SELECT bnb_price FROM constants) / 1e18
            END AS bnb_amount,
            fmt.amount / 1e18 AS token_amount,
            fmt.evt_block_time AS block_time,
            fmt.evt_block_number AS block_slot,
            COALESCE(fmt.evt_tx_index, 0) AS tx_index,
            'fourmeme' AS project_program_id,
            to_unixtime(fmt.evt_block_time) - to_unixtime(fmt.evt_block_time) % ci.monitor_interval AS block_time_unix
        FROM four_meme_multichain.tokenmanager2_evt_tokensale fmt
        LEFT JOIN dune.jimrandazzo56.result_bsc_creator c ON c.token = fmt.token
        CROSS JOIN constants AS ci
        WHERE fmt.evt_block_time >= (SELECT startDate FROM constants) AND chain = 'bnb'

        UNION ALL

        SELECT 
            fmt.token,
            fmt.evt_tx_from AS wallet,
            'buy' AS swap_type,
            eth / 1e18 AS bnb_amount,
            fmt.amount / 1e18 AS token_amount,
            fmt.evt_block_time AS block_time,
            fmt.evt_block_number AS block_slot,
            COALESCE(fmt.evt_index, 0) AS tx_index,
            'flap' AS project,
            to_unixtime(fmt.evt_block_time) - to_unixtime(fmt.evt_block_time) % ci.monitor_interval AS block_time_unix
        FROM flap_bnb.portal_evt_tokenbought fmt
        LEFT JOIN dune.jimrandazzo56.result_bsc_creator c ON c.token = fmt.token
        CROSS JOIN constants AS ci
        WHERE fmt.evt_block_time >= (SELECT startDate FROM constants)

        UNION ALL

        SELECT 
            fmt.token,
            fmt.evt_tx_from AS wallet,
            'sell' AS swap_type,
            eth / 1e18 AS bnb_amount,
            fmt.amount / 1e18 AS token_amount,
            fmt.evt_block_time AS block_time,
            fmt.evt_block_number AS block_slot,
            COALESCE(fmt.evt_index, 0) AS tx_index,
            'flap' AS project,
            to_unixtime(fmt.evt_block_time) - to_unixtime(fmt.evt_block_time) % ci.monitor_interval AS block_time_unix
        FROM flap_bnb.portal_evt_tokensold fmt
        LEFT JOIN dune.jimrandazzo56.result_bsc_creator c ON c.token = fmt.token
        CROSS JOIN constants AS ci
        WHERE fmt.evt_block_time >= (SELECT startDate FROM constants)

        UNION ALL

        SELECT 
            mt.token AS token,
            tx_from AS wallet,
            'buy' AS swap_type,
            CASE
                WHEN dt.token_sold_address = 0xbb4cdb9cbd36b01bd1cbaebf2de08d9173bc095c THEN token_sold_amount
                WHEN dt.token_sold_address = 0x0000000000000000000000000000000000000000 THEN token_sold_amount
                WHEN dt.token_sold_address = 0x000Ae314E2A2172a039B26378814C252734f556A THEN token_sold_amount * (SELECT aster_price FROM constants) / (SELECT bnb_price FROM constants)
                WHEN dt.token_sold_address = 0x8d0d000ee44948fc98c9b98a4fa4921476f08b0d THEN token_sold_amount / (SELECT bnb_price FROM constants)
                WHEN dt.token_sold_address = 0x55d398326f99059ff775485246999027b3197955 THEN token_sold_amount / (SELECT bnb_price FROM constants)
            END AS bnb_amount,
            token_bought_amount AS token_amount,
            block_time,
            block_number AS block_slot,
            COALESCE(evt_index, 0) AS tx_index,
            mt.project AS project,
            to_unixtime(block_time) - to_unixtime(block_time) % ci.monitor_interval AS block_time_unix
        FROM 
            dex.trades dt
        INNER JOIN migrations mt ON mt.token = dt.token_bought_address
        CROSS JOIN constants AS ci
        WHERE 
            block_time >= (SELECT startDate FROM constants)
            AND blockchain = 'bnb' 
            AND dt.project = 'pancakeswap'

        UNION ALL

        SELECT 
            mt.token AS token,
            tx_from AS wallet,
            'sell' AS swap_type,
            CASE
                WHEN dt.token_bought_address = 0x0000000000000000000000000000000000000000 THEN token_bought_amount
                WHEN dt.token_bought_address = 0xbb4cdb9cbd36b01bd1cbaebf2de08d9173bc095c THEN token_bought_amount
                WHEN dt.token_bought_address = 0x000Ae314E2A2172a039B26378814C252734f556A THEN token_bought_amount * (SELECT aster_price FROM constants) / (SELECT bnb_price FROM constants)
                WHEN dt.token_bought_address = 0x8d0d000ee44948fc98c9b98a4fa4921476f08b0d THEN token_bought_amount / (SELECT bnb_price FROM constants)
                WHEN dt.token_bought_address = 0x55d398326f99059ff775485246999027b3197955 THEN token_bought_amount / (SELECT bnb_price FROM constants)
            END AS bnb_amount,
            token_sold_amount AS token_amount,
            block_time,
            block_number AS block_slot,
            COALESCE(evt_index, 0) AS tx_index,
            mt.project AS project,
            to_unixtime(block_time) - to_unixtime(block_time) % ci.monitor_interval AS block_time_unix
        FROM 
            dex.trades dt
        INNER JOIN migrations mt ON mt.token = dt.token_sold_address
        CROSS JOIN constants AS ci
        WHERE 
            block_time >= (SELECT startDate FROM constants)
            AND blockchain = 'bnb' 
            AND dt.project = 'pancakeswap'
    )
    SELECT
        *,
        bnb_amount * 1e6 * ci.bnb_price / token_amount AS mc
    FROM trades_temp
    CROSS JOIN constants AS ci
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
        OR mc < prev_mc * 0.95
        OR mc > prev_mc * 1.05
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
        LEAD(tbs.block_slot) OVER (PARTITION BY tbs.token ORDER BY tbs.block_slot) AS next_block_slot,
        LEAD(tbs.close_mc) OVER (PARTITION BY tbs.token ORDER BY tbs.block_slot) AS next_close_mc
    FROM (
        SELECT DISTINCT token, block_slot, open_mc, close_mc
        FROM trades_by_slot_base
    ) tbs
),
first_buy_mc_temp AS (
    SELECT
        t.wallet,
        t.token,
        t.mc AS buy_mc,
        t.bnb_amount AS buy_sol,
        t.project,
        t.block_time AS buy_block_time,
        t.block_slot AS buy_block_slot,
        CASE WHEN c.dev = t.wallet THEN 1 ELSE 0 END AS is_creator,
        date_diff('second', COALESCE(c.block_time, (NOW() - INTERVAL '20' day)), t.block_time) AS token_age
    FROM (
        SELECT
            wallet,
            token,
            mc,
            project,
            block_time,
            block_slot,
            bnb_amount,
            ROW_NUMBER() OVER (PARTITION BY wallet, token ORDER BY block_time) AS rn
        FROM trades
        WHERE swap_type = 'buy'
    ) t
    LEFT JOIN (
        SELECT token, block_time, dev FROM dune.jimrandazzo56.result_bsc_creator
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
                (ci.bonding_selection_mode = 1 AND fbmt.project IN ('fourmeme', 'flap')) OR 
                (ci.bonding_selection_mode = 2 AND fbmt.project NOT IN ('fourmeme', 'flap')) OR
                ci.bonding_selection_mode = 3
            ) AND
            (
                (ci.include_fourmeme AND fbmt.project = 'fourmeme' AND varbinary_substring(fbmt.token, 1, 2) != 0x4444) OR
                (ci.include_flap AND fbmt.project = 'flap') OR
                (ci.include_binance_exclusive AND fbmt.project = 'fourmeme' AND varbinary_substring(fbmt.token, 1, 2) = 0x4444) OR
                (fbmt.project = 'fourmeme-mig' OR fbmt.project = 'flap-mig')
            ) AND
            fbmt.buy_sol >= ci.min_first_buy AND fbmt.buy_sol <= ci.max_first_buy
        ) AS is_valid,
        tbs.next_open_mc AS real_buy_mc,
        tbs.next_block_slot AS real_buy_block_slot
    FROM first_buy_mc_temp fbmt
    LEFT JOIN trades_by_slot tbs ON fbmt.token = tbs.token AND tbs.block_slot = fbmt.buy_block_slot
    CROSS JOIN constants AS ci
),
trade_aggregates AS (
    WITH ordered_trades AS (
        SELECT
            t.wallet,
            t.token,
            t.swap_type,
            t.token_amount,
            t.bnb_amount,
            t.block_time,
            t.block_slot,
            -- Cumulative sum of buy and sell token_amounts, ordered by block_slot
            SUM(CASE WHEN t.swap_type = 'buy' THEN t.token_amount ELSE 0 END) OVER (PARTITION BY t.wallet, t.token ORDER BY t.block_slot ASC ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS cum_buy_token,
            SUM(CASE WHEN t.swap_type = 'sell' THEN t.token_amount ELSE 0 END) OVER (PARTITION BY t.wallet, t.token ORDER BY t.block_slot ASC ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS cum_sell_token,
            -- Cumulative sum of buy and sell bnb_amounts, ordered by block_slot
            SUM(CASE WHEN t.swap_type = 'buy' THEN t.bnb_amount ELSE 0 END) OVER (PARTITION BY t.wallet, t.token ORDER BY t.block_slot ASC ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS cum_buy_sol,
            SUM(CASE WHEN t.swap_type = 'sell' THEN t.bnb_amount ELSE 0 END) OVER (PARTITION BY t.wallet, t.token ORDER BY t.block_slot ASC ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS cum_sell_sol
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
            SUM(CASE WHEN t.swap_type = 'buy' THEN -t.bnb_amount ELSE t.bnb_amount END) AS tokenProfit,
            SUM(CASE WHEN t.swap_type = 'buy' THEN t.bnb_amount ELSE 0 END) AS total_buy_sol,
            SUM(CASE WHEN t.swap_type = 'sell' THEN t.bnb_amount ELSE 0 END) AS total_sell_sol,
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
        CASE
            WHEN (SELECT calc_real_buy_point FROM constants) = true THEN fb.real_buy_mc
            ELSE fb.buy_mc
        END AS first_buy_mc,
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
        CASE WHEN fake.token IS NOT NULL THEN 1 ELSE 0 END AS is_fake,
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
            fb1.token_age,
            fb1.real_buy_mc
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
        SELECT token FROM dune.jimrandazzo56.result_bsc_blacklist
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
),
filteredTokens AS (
    SELECT
        it.*,
        (
            CASE 
                WHEN token_age < 600 THEN 100
                WHEN token_age < 900 THEN 90
                WHEN token_age < 1200 THEN 80
                WHEN token_age < 3600 THEN 70
                ELSE 60
            END
        ) AS age_metrics,
        (
            CASE
                WHEN first_buy_mc < 8 THEN 100
                WHEN first_buy_mc < 15 THEN 85
                ELSE 70
            END
        ) AS mc_metrics,
        (
            CASE
                -- WHEN hold_pnl > 5 THEN 130
                WHEN hold_pnl > 3.5 THEN 100
                WHEN hold_pnl > 2 THEN 80
                WHEN hold_pnl > 1.3 THEN 60
                WHEN hold_pnl > 0.8 THEN 50
                ELSE 40
            END
        ) AS hold_pnl_metrics,
        (
            CASE 
                -- WHEN valid_rise > 6 THEN 120
                WHEN valid_rise > 4 THEN 100
                WHEN valid_rise > 2 THEN 80
                ELSE 40
            END
        ) AS valid_rise_metrics,
        (
            CASE
                WHEN hold_time < 30 THEN 60
                WHEN hold_time < 60 THEN 80
                WHEN hold_time < 300 THEN 90
                WHEN hold_time < 1800 THEN 100
                WHEN hold_time < 3600 THEN 80
                ELSE 70
            END
        ) AS hold_time_metrics,
        (
            CASE 
                -- WHEN pnl > 3.5 THEN 100
                WHEN pnl > 2.5 THEN 90
                WHEN pnl > 1.5 THEN 80
                WHEN pnl > 0.8 THEN 70
                ELSE 60
            END
        ) AS pnl_metrics,
        (
            CASE
                WHEN max_rise >= 6 THEN 100
                WHEN max_rise >= 4 THEN 80
                WHEN max_rise >= 2 THEN 70
                ELSE 50
            END
        ) AS rise_metrics,
        200 - buy_rise * 100 AS buy_rise_metrics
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
        SUM(CASE WHEN is_valid THEN LN(hold_pnl + 1) / LN(2) ELSE 0 END) / COUNT_IF(is_valid) AS hold_pnl_log,
        SUM(CASE WHEN is_valid THEN LN(ath_mc / first_buy_mc) / LN(2) ELSE 0 END) / COUNT_IF(is_valid) AS rise_log,
        SUM(CASE WHEN is_valid THEN LN(valid_rise) / LN(2) ELSE 0 END) / COUNT_IF(is_valid) AS hold_rise_log,
        (SUM(CASE WHEN is_valid THEN total_sell_sol ELSE 0 END) - SUM(CASE WHEN is_valid THEN total_buy_sol ELSE 0 END)) 
            / NULLIF(SUM(CASE WHEN is_valid THEN total_buy_sol ELSE 0 END), 0) AS totalpnl,
        COUNT_IF(is_valid) AS count,
        COUNT_IF(is_valid AND (hold_time < 10)) AS eating_valid_count,
        COUNT_IF(hold_time < 10) AS eating_all_count,
        COUNT_IF(is_valid AND is_bundle = 1) AS bundle_count,
        COUNT_IF(is_valid AND first_rise_duration >= 0) AS rise_rise,
        COUNT_IF(is_valid AND first_rise_duration >= 0 AND first_rise_duration * INTERVAL '1' second >= (SELECT rise_filter_min_time FROM constants) AND first_rise_duration * INTERVAL '1' second <= (SELECT rise_filter_max_time FROM constants)) AS rise_rise_filter,
        COUNT_IF(is_valid AND first_dump_duration >= 0 AND first_dump_duration < (SELECT dump_limit_time FROM constants)) AS dump_count,
        COUNT_IF(is_valid AND first_2x_duration >= 0) AS rise_2x,
        COUNT_IF(is_valid AND first_3x_duration >= 0) AS rise_3x,
        COUNT_IF(is_valid AND first_5x_duration >= 0) AS rise_5x,
        SUM(CASE WHEN is_valid THEN valid_rise ELSE 0 END) / COUNT_IF(is_valid) AS hold_rise_avg,
        COUNT_IF(is_valid AND valid_rise >= 2) AS hold_rise_2x,
        COUNT_IF(is_valid AND valid_rise >= 3) AS hold_rise_3x,
        COUNT_IF(is_valid AND valid_rise >= 5) AS hold_rise_5x,
        SUM(CASE WHEN is_valid AND first_2x_duration >= 0 THEN first_2x_duration ELSE 0 END) AS rise_2x_time,
        SUM(CASE WHEN is_valid AND first_3x_duration >= 0 THEN first_3x_duration ELSE 0 END) AS rise_3x_time,
        SUM(CASE WHEN is_valid AND first_5x_duration >= 0 THEN first_5x_duration ELSE 0 END) AS rise_5x_time,
        SUM(CASE WHEN is_valid AND first_rise_duration >= 0 THEN first_rise_duration ELSE 0 END) AS rise_rise_time,
        COUNT_IF(is_valid AND valid_rise >= 4 AND hold_pnl <= 1.5) AS fake_seller,
        COUNT_IF(is_valid AND pnl >= 0.8) AS pnl_1x,
        COUNT_IF(is_valid AND pnl >= 2) AS pnl_2x,
        COUNT_IF(is_valid AND pnl >= 3) AS pnl_3x,
        COUNT_IF(is_valid AND is_mig = 1) AS mig_count,
        SUM(CASE WHEN is_valid AND is_mig = 1 THEN mig_time ELSE 0 END) AS mig_time,
        COUNT(DISTINCT ft.token) AS token_count,
        COUNT_IF(first_buy_project = 'fourmeme' OR first_buy_project = 'flap') AS bonding_count,
        COUNT_IF(is_valid AND is_creator = 1) AS creator_count,
        COUNT_IF(is_valid AND buy_rise > 1.3) AS follow_count,
        SUM(CASE WHEN is_valid THEN (age_metrics + mc_metrics * 2 + hold_pnl_metrics * 2 + valid_rise_metrics * 2 + hold_time_metrics + pnl_metrics + rise_metrics / 2 + buy_rise_metrics * 2) / 12.5 ELSE 0 END) AS total_metrics,
        COUNT_IF(is_valid AND is_fake = 1) AS fake_count,
        SUM(CASE WHEN is_valid THEN age_metrics ELSE 0 END) AS age_metrics_sum,
        SUM(CASE WHEN is_valid THEN mc_metrics ELSE 0 END) AS mc_metrics_sum,
        SUM(CASE WHEN is_valid THEN hold_pnl_metrics ELSE 0 END) AS hold_pnl_metrics_sum,
        SUM(CASE WHEN is_valid THEN valid_rise_metrics ELSE 0 END) AS valid_rise_metrics_sum,
        SUM(CASE WHEN is_valid THEN hold_time_metrics ELSE 0 END) AS hold_time_metrics_sum,
        SUM(CASE WHEN is_valid THEN pnl_metrics ELSE 0 END) AS pnl_metrics_sum,
        SUM(CASE WHEN is_valid THEN rise_metrics ELSE 0 END) AS rise_metrics_sum,
        SUM(CASE WHEN is_valid THEN buy_rise_metrics ELSE 0 END) AS buy_rise_metrics_sum,
        SLICE(ARRAY_AGG(
            CAST(ft.token AS VARCHAR)
        ), 1, 20) AS tokens
    FROM filteredTokens ft
    GROUP BY ft.wallet
),
results AS (
    SELECT
        wi.wallet AS address,
        token_count AS total_count,
        bonding_count,
        count AS filtered_count,
        fake_count AS scam,
        follow_count,
        dump_count,
        mig_count,
        fake_seller,
        first_trade,
        last_trade,
        CASE WHEN count > 0 THEN mig_time / count ELSE 0 END AS avg_mig_time,
        hold_rise_avg,
        CASE WHEN count > 0 THEN hold_rise_2x * 100.0 / count ELSE 0 END AS hold_rise_2x,
        CASE WHEN count > 0 THEN hold_rise_3x * 100.0 / count ELSE 0 END AS hold_rise_3x,
        CASE WHEN count > 0 THEN hold_rise_5x * 100.0 / count ELSE 0 END AS hold_rise_5x,
        rise_rise AS rise_count,
        CASE WHEN count > 0 THEN rise_rise * 100.0 / count ELSE 0 END AS rise_ratio,
        rise_rise_filter AS rise_cond_count,
        CASE WHEN count > 0 THEN rise_rise_filter * 100.0 / count ELSE 0 END AS rise_cond_ratio,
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
        totalProfit AS total_profit,
        buy_sol,
        sell_sol,
        totalpnl,
        pnl_log,
        rise_log,
        hold_rise_log,
        hold_pnl_log,
        creator_count,
        CASE WHEN count > 0 THEN creator_count * 100.0 / count ELSE 0 END AS creator_ratio,
        eating_valid_count,
        CASE WHEN count > 0 THEN eating_valid_count * 100.0 / count ELSE 0 END AS eating_valid_ratio,
        eating_all_count,
        CASE WHEN token_count > 0 THEN eating_all_count * 100.0 / token_count ELSE 0 END AS eating_all_ratio,
        CASE WHEN count > 0 THEN total_metrics / count ELSE 0 END AS total_metrics,
        CASE WHEN count > 0 THEN fake_count * 100.0 / count ELSE 0 END AS scam_ratio,
        json_format(CAST(wi.tokens AS JSON)) AS tokens,
        CASE WHEN count > 0 THEN age_metrics_sum / count ELSE 0 END AS age_metrics,
        CASE WHEN count > 0 THEN mc_metrics_sum / count ELSE 0 END AS mc_metrics,
        CASE WHEN count > 0 THEN hold_pnl_metrics_sum / count ELSE 0 END AS hold_pnl_metrics,
        CASE WHEN count > 0 THEN valid_rise_metrics_sum / count ELSE 0 END AS valid_rise_metrics,
        CASE WHEN count > 0 THEN hold_time_metrics_sum / count ELSE 0 END AS hold_time_metrics,
        CASE WHEN count > 0 THEN pnl_metrics_sum / count ELSE 0 END AS pnl_metrics,
        CASE WHEN count > 0 THEN rise_metrics_sum / count ELSE 0 END AS rise_metrics,
        CASE WHEN count > 0 THEN buy_rise_metrics_sum / count ELSE 0 END AS buy_rise_metrics
    FROM walletInfo wi
)
SELECT
    r.*,
    ROW_NUMBER() OVER (ORDER BY r.mig_ratio DESC, r.total_metrics DESC) AS row_num
FROM results r
WHERE 
    r.total_count <= 20
    AND r.filtered_count >= 2 AND r.filtered_count <= 5
    AND r.scam <= 1
    AND r.creator_count <= 1

    AND r.rise_count >= 1 AND r.rise_ratio >= 50
    -- AND r.rise_cond_count >= 1 AND r.rise_cond_ratio >= 50
    -- AND r.last_trade - r.first_trade >= INTERVAL '12' HOUR
    -- AND r.first_trade >= TIMESTAMP '2025-09-20'
    
ORDER BY r.total_metrics DESC
