WITH
constants AS (
    SELECT
        TIMESTAMP '2026-04-10' AS startDate,
        TIMESTAMP '2026-04-14' AS endDate,

        --------  FOR COUNT_FILTERED  ---------

        0 AS min_buy_mc,  -- k
        12 AS max_buy_mc, -- k
        0 AS min_token_age, -- seconds
        20 AS max_token_age, -- seconds
        0.1 AS min_first_buy, -- SOL
        8 AS max_first_buy, -- SOL 
        0 AS min_total_buy, -- SOL
        100 AS max_total_buy, -- SOL

        --------  NOT FOR COUNT_FILTERED  ---------

        2.5 AS rise_filter, -- multiplier
        0.5 AS down_filter, -- multiplier
        600 AS rise_filter_time, -- seconds
        false AS has_pump, -- boolean
        false AS has_launchlab, -- boolean
        false AS has_meteora, -- boolean
        false AS has_heaven, -- boolean
        true AS has_mayhem, -- boolean
        2 AS bonding_filter_mode, -- 1: both, 2: only bonding buy, 3: only after-bonding buy
        0.1 AS min_sol_balance -- SOL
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
            block_time >= TIMESTAMP '2026-03-15'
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
-- OPTIMIZED: Split mayhem_mint join and reduce joined rows as much as possible using subquery and only join when necessary.

-- First, flag trades that could potentially match a mayhem_mint token using EXISTS rather than a broad LEFT JOIN:

pump_launchlab_meteora_trades AS (
    -- mayhem mints once (~100k); IN semi-joins hash-probe trades instead of correlated EXISTS per row
    WITH mayhem_tokens AS (
        SELECT token
        FROM dune.jimrandazzo56_team_ee7b6c31.result_sol_creators
        WHERE project = 'pump-mayhem'
    ),
    filtered_trades AS (
        SELECT
            t.*,
            spt.price AS sol_price,
            (
                t.token_bought_mint_address IN (SELECT token FROM mayhem_tokens)
                OR t.token_sold_mint_address IN (SELECT token FROM mayhem_tokens)
            ) AS has_mayhem_token
        FROM dex_solana.trades t
        LEFT JOIN sol_price_table spt
            ON spt.block_date = t.block_date
        WHERE
            t.block_time >= (SELECT startDate FROM constants)
            AND t.block_time <= (SELECT endDate FROM constants)
            AND (
                ((SELECT has_pump FROM constants) AND (t.project = 'pumpdotfun' OR t.project = 'pumpswap'))
                OR
                ((SELECT has_mayhem FROM constants) AND (t.project = 'pumpdotfun' OR t.project = 'pumpswap'))
                OR
                ((SELECT has_launchlab FROM constants) AND (t.project = 'raydium_launchlab' OR t.project = 'raydium'))
                OR
                ((SELECT has_meteora FROM constants) AND (t.project = 'meteora' AND t.version IN (3, 4)))
            )
            AND t.token_bought_mint_address != 'Es9vMFrzaCERmJfrF4H2FYD4KCoNkY11McCe8BenwNYB'
            AND t.token_sold_mint_address != 'EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v'
            AND t.project_main_id != 'CAMMCzo5YL8w4VFF8KVHrK22GGUsp5VTaW7grrKgrWqK'
    )
    SELECT
        (
            CASE
                WHEN token_bought_mint_address IN (
                    'So11111111111111111111111111111111111111112', 
                    'USD1ttGY1N17NEEHLmELoaybftRBUSErhqYiQzvEmuB'
                ) THEN token_sold_mint_address
                ELSE token_bought_mint_address
            END
        ) AS token,
        trader_id AS wallet,
        (
            CASE
                WHEN token_bought_mint_address IN (
                    'So11111111111111111111111111111111111111112', 
                    'USD1ttGY1N17NEEHLmELoaybftRBUSErhqYiQzvEmuB'
                ) THEN 'sell'
                ELSE 'buy'
            END
        ) AS swap_type,
        (
            CASE
                WHEN token_bought_mint_address = 'So11111111111111111111111111111111111111112' THEN token_bought_amount
                WHEN token_bought_mint_address = 'USD1ttGY1N17NEEHLmELoaybftRBUSErhqYiQzvEmuB' THEN token_bought_amount / sol_price
                WHEN token_sold_mint_address = 'So11111111111111111111111111111111111111112' THEN token_sold_amount
                WHEN token_sold_mint_address = 'USD1ttGY1N17NEEHLmELoaybftRBUSErhqYiQzvEmuB' THEN token_sold_amount / sol_price
                ELSE token_sold_amount
            END
        ) AS sol_amount,
        (
            CASE
                WHEN token_bought_mint_address IN (
                    'So11111111111111111111111111111111111111112', 
                    'USD1ttGY1N17NEEHLmELoaybftRBUSErhqYiQzvEmuB'
                ) THEN token_sold_amount
                ELSE token_bought_amount
            END
        ) AS token_amount,
        -- Ensure mc is DOUBLE
        CAST(amount_usd * pow(10, 6) / (
            CASE
                WHEN token_bought_mint_address IN (
                    'So11111111111111111111111111111111111111112', 
                    'USD1ttGY1N17NEEHLmELoaybftRBUSErhqYiQzvEmuB'
                ) THEN token_sold_amount
                ELSE token_bought_amount
            END
        ) AS DOUBLE) AS mc,
        block_time,
        block_slot,
        amount_usd,
        (
            CASE
                WHEN project = 'pumpdotfun' AND has_mayhem_token THEN 'pump-mayhem'
                WHEN project = 'pumpdotfun' THEN 'pump'
                WHEN project = 'pumpswap' THEN 'pump-mig'
                WHEN project = 'raydium_launchlab' THEN 'launchlab'
                WHEN project = 'raydium' THEN 'launchlab-mig'
                WHEN project = 'meteora' AND version = 4 THEN 'meteoradbc'
                WHEN project = 'meteora' AND version = 3 THEN 'meteora-mig'
            END
        ) AS project
    FROM filtered_trades
    WHERE
        (
            -- carefully keep logic with new flag
            ((SELECT has_pump FROM constants) AND (project = 'pumpdotfun' OR project = 'pumpswap') AND NOT has_mayhem_token)
            OR
            ((SELECT has_mayhem FROM constants) AND (project = 'pumpdotfun' AND has_mayhem_token))
            OR
            ((SELECT has_launchlab FROM constants) AND (project = 'raydium_launchlab' OR project = 'raydium'))
            OR
            ((SELECT has_meteora FROM constants) AND (project = 'meteora' AND version IN (3, 4)))
        )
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
    )
    ORDER BY block_slot ASC
),
trades_for_ath AS (
    SELECT token, mc, block_time, block_slot
    FROM trades
    WHERE swap_type = 'buy' AND amount_usd > 10 AND amount_usd < 500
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
),
creators AS (
    SELECT
        token,
        block_time
    FROM (
        SELECT
            token,
            block_time,
            ROW_NUMBER() OVER (PARTITION BY token ORDER BY block_slot ASC) AS rn
        FROM trades
        WHERE project IN ('pump', 'launchlab', 'heaven', 'meteoradbc', 'pump-mayhem')
    ) t
    WHERE rn = 1
),
creators_aggregates AS (
    SELECT
        t1.*,
        t2.dev
    FROM creators t1
    LEFT JOIN dune.nezha_family.result_token_creators t2 ON t1.token = t2.token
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
balance_filtered AS (
    SELECT address
    FROM solana_utils.latest_balances
    WHERE sol_balance >= (SELECT min_sol_balance FROM constants)
),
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
    INNER JOIN balance_filtered bf ON t.wallet = bf.address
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
        -- CASE WHEN fb.buy_block_slot < tath.ath_block_slot THEN 1 ELSE 0 END AS is_buy_before_ath,
        -- CASE WHEN ta.min_sell_time > m.mig_block_time THEN 1 ELSE 0 END AS is_sell_after_mig,
        -- CASE WHEN fb.buy_block_slot < COALESCE(m.mig_block_slot, 0) THEN 1 ELSE 0 END AS is_mig,
        -- CASE WHEN fb.buy_block_slot >= COALESCE(m.mig_block_slot, 0) - 2 AND COALESCE(m.mig_block_slot, 0) > 0 THEN 1 ELSE 0 END AS is_bundle,
        fb.buy_block_slot,
        COALESCE(m.mig_block_slot, 0) AS mig_block_slot,
        date_diff('second', c.block_time, fb.buy_block_time) AS token_age,
        date_diff('second', fb.buy_block_time, m.mig_block_time) AS mig_time,
        c.dev AS creator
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
                (c.bonding_filter_mode = 2 AND first_buy_project IN ('pump', 'launchlab', 'meteoradbc', 'heaven', 'pump-mayhem')) OR 
                (c.bonding_filter_mode = 3 AND first_buy_project NOT IN ('pump', 'launchlab', 'meteoradbc', 'pump-mayhem')) OR
                c.bonding_filter_mode = 1
            ) AND
            first_buy_sol >= c.min_first_buy AND first_buy_sol <= c.max_first_buy AND
            total_buy_sol >= c.min_total_buy AND total_buy_sol <= c.max_total_buy
        ) AS is_filtered,
        IF(first_buy_project NOT IN ('pump', 'launchlab', 'meteoradbc', 'heaven', 'pump-mayhem'), true, false) AS after_mig_trade,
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
        -- COUNT_IF(after_mig_trade) AS after_mig_count,
        COUNT_IF(is_filtered) AS count_filtered,
        -- COUNT_IF(is_filtered AND is_bundle = 1) AS bundle_count,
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
        -- COUNT_IF(is_filtered AND is_mig = 1) AS migrated_count,
        -- SUM(CASE WHEN is_filtered AND is_mig = 1 THEN mig_time ELSE 0 END) AS mig_time,
        -- COUNT_IF(is_filtered AND is_buy_before_ath = 1) AS buy_before_ath_count,
        -- COUNT_IF(is_filtered AND is_sell_after_mig = 1) AS sell_after_mig_count,
        COUNT_IF(is_blacklisted) AS blacklist_count,
        COUNT_IF(is_filtered AND creator = wallet) AS created_count,
        COUNT(DISTINCT token) AS total_token_count
        -- COUNT_IF(first_buy_project = 'meteoradbc' OR first_buy_project = 'meteora-mig') AS meteora_count,
        -- COUNT_IF(first_buy_project = 'pump' OR first_buy_project = 'pump-mig') AS pump_count,
        -- COUNT_IF(first_buy_project = 'launchlab' OR first_buy_project = 'launchlab-mig') AS launchlab_count,
        -- COUNT_IF(is_filtered AND (first_buy_project = 'meteoradbc' OR first_buy_project = 'meteora-mig')) AS meteora_valid_count,
        -- COUNT_IF(is_filtered AND (first_buy_project = 'pump' OR first_buy_project = 'pump-mig')) AS pump_valid_count,
        -- COUNT_IF(is_filtered AND (first_buy_project = 'launchlab' OR first_buy_project = 'launchlab-mig')) AS launchlab_valid_count
    FROM filteredTokens
    GROUP BY wallet
),
results AS (
    SELECT
        wi.wallet AS wallet_address,
        totalpnl,
        CASE WHEN count_filtered > 0 THEN count_rise_filter * 100.0 / count_filtered ELSE 0 END AS rise_cond_met,
        CASE WHEN count_filtered > 0 THEN went_3x * 100.0 / count_filtered ELSE 0 END AS went_3x,
        CASE WHEN count_filtered > 0 THEN went_5x * 100.0 / count_filtered ELSE 0 END AS went_5x,
        CAST(count_filtered as double) / CAST(total_token_count as double) AS filtered_percentage,
        get_href(
            concat('https://gmgn.ai/sol/address/', wi.wallet),
            concat(substring(wi.wallet, 1, 5),'...',substring(wi.wallet, -3, 3))
        ) AS "Wallet",
        totalProfit,
        max_pnl,
        -- pnl_log,
        total_token_count,
        count_filtered - created_count AS count_filtered,
        -- after_mig_count,
        created_count,
        -- meteora_count,
        -- pump_count,
        -- avg_buy_count,
        -- avg_sell_count,
        -- launchlab_count,
        -- meteora_valid_count,
        -- pump_valid_count,
        -- launchlab_valid_count,
        -- migrated_count,
        -- fake_seller,
        -- last_trade,
        -- COALESCE(sw.silence, 0) AS silence_days,
        -- CASE WHEN count_filtered > 0 THEN mig_time / count_filtered ELSE 0 END AS avg_mig_time,
        CASE WHEN count_filtered > 0 THEN rise_rise * 100.0 / count_filtered ELSE 0 END AS rise_cond,
        CASE WHEN count_filtered > 0 THEN went_2x * 100.0 / count_filtered ELSE 0 END AS went_2x,
        CASE WHEN went_2x > 0 THEN went_2x_time / went_2x ELSE 0 END AS w_2x_time,
        CASE WHEN went_3x > 0 THEN went_3x_time / went_3x ELSE 0 END AS w_3x_time,
        CASE WHEN went_5x > 0 THEN went_5x_time / went_5x ELSE 0 END AS w_5x_time,
        CASE WHEN count_filtered > 0 THEN pnl_2x * 100.0 / count_filtered ELSE 0 END AS pnl_2x_percentage,
        CASE WHEN count_filtered > 0 THEN pnl_3x * 100.0/ count_filtered ELSE 0 END AS pnl_3x_percentage,
        CASE WHEN count_filtered > 0 THEN pnl_5x * 100.0/ count_filtered ELSE 0 END AS pnl_5x_percentage,
        -- CASE WHEN count_filtered > 0 THEN bundle_count * 100.0 / count_filtered ELSE 0 END AS bundle_ratio,
        -- CASE WHEN count_filtered > 0 THEN migrated_count * 100.0 / count_filtered ELSE 0 END AS migration_ratio,
        -- CASE WHEN count_filtered > 0 THEN buy_before_ath_count * 100.0 / count_filtered ELSE 0 END AS buy_before_ath,
        -- CASE WHEN count_filtered > 0 THEN sell_after_mig_count * 100.0 / count_filtered ELSE 0 END AS sell_after_mig,
        CASE WHEN count_filtered > 0 THEN pnl_1x * 100.0 / count_filtered ELSE 0 END AS win_rate,
        buy_sol,
        sell_sol,
        rise_log,
        blacklist_count AS black_count
        -- st.valid_count AS valid_sol_transfer_count
    FROM walletInfo wi
    -- LEFT JOIN dune.ivoshere1123.result_sol_transfers st ON st.to_owner = wi.wallet
    WHERE count_filtered - created_count > 0
)
SELECT r.* 
FROM results r
WHERE 
    r.total_token_count <= 10
    AND r.count_filtered >= 3
    --------- MANDATORY FILTERS ---------

    -- r.total_token_count <= 100 -- total token count
    -- AND r.count_filtered >= 1 -- token filtered count
    -- AND r.count_filtered * 100.0 / r.total_token_count >= 30 -- token filtered percentage
    -- AND r.black_count = 0 -- blacklisted count

    --------- OPTIONAL FILTERS ---------

    -- AND r.rise_cond_met >= 80 -- rise condition percentage
    -- AND r.totalpnl >= 0.5 -- totalpnl
    -- AND r.max_pnl >= 1 -- max pnl
    -- AND r.totalProfit > 0 -- total profit
    -- AND r.win_rate >= 100 -- win rate

    -- AND r.went_2x >= 80 -- ATH 2x percentage
    -- AND r.went_3x > 0 -- ATH 3x percentage
    -- AND r.went_5x > 0 -- ATH 3x percentage
    -- AND r.pnl_2x_percentage >= 40 -- PNL 2x percentage
    -- AND r.pnl_3x_percentage >= 30 -- PNL 3x percentage
    -- AND r.pnl_5x_percentage >= 20 -- PNL 5x percentage

    -- AND r.created_count <= 2 -- token creation count
    -- AND r.created_count * 100.0 / r.count_filtered < 100 -- token creation percentage
    -- AND r.avg_buy_count <= 5 -- avg buy count
    -- AND r.avg_sell_count <= 10 -- avg sell count

    -- AND r.after_mig_count -- Filter as you wish
    

    --------- USELESS FILTERS ---------

    -- AND r.silence_days >= 15
    -- AND r.start_again >= TIMESTAMP '2025-08-01'
    -- AND r.first_trade >= TIMESTAMP '2025-08-02'
    -- AND r.fake_seller >= 1 -- fake seller count
    -- AND r.migrated_count >= 1 -- count
    -- AND r.migration_ratio >= 50 -- percentage
-- ORDER BY r.totalpnl DESC
-- ORDER BY r.went_3x DESC, r.went_5x DESC, r.count_filtered DESC, r.totalpnl DESC, r.went_2x DESC
-- LIMIT 100;