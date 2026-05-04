WITH
constants AS (
    SELECT
        (NOW() - INTERVAL '7' day) AS startDate,
        -------------------Bloom Filters-------------------
        0 AS min_buy_mc,
        15 AS max_buy_mc,
        0 AS min_token_age,
        8640000 AS max_token_age,
        0.1 AS min_first_buy,
        100 AS max_first_buy,
        -------------------------------------------------------------
        3 AS rise_filter,
        0 * INTERVAL '1' second AS rise_filter_min_time,
        1200 * INTERVAL '1' second AS rise_filter_max_time,

        30 AS dump_percent,
        150 AS dump_limit_time,

        20 * INTERVAL '1' minute AS monitor_time,  -- works for hold_rise and rise calculation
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
        ARRAY_AGG(CAST(ft.token AS VARCHAR)) FILTER (WHERE ft.is_valid) AS filtered_tokens,
        ARRAY_AGG(ft.first_buy_project) FILTER (WHERE ft.is_valid) AS platforms,
        ARRAY_AGG(ft.token_age) FILTER (WHERE ft.is_valid) AS ages,
        ARRAY_AGG(ft.first_buy_mc) FILTER (WHERE ft.is_valid) AS first_buy_mcs,
        ARRAY_AGG(ft.first_buy_sol) FILTER (WHERE ft.is_valid) AS first_buy_sols,
        ARRAY_AGG(COALESCE(ft.valid_rise, 1)) FILTER (WHERE ft.is_valid) AS hold_rises,
        ARRAY_AGG(ft.pnl) FILTER (WHERE ft.is_valid) AS pnl,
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