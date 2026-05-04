WITH
constants AS (
    SELECT
        (NOW() - INTERVAL '15' day) AS startDate
)
SELECT 
    tc.token AS token,
    COALESCE(la.quote, 0x0000000000000000000000000000000000000000) AS quote,
    tc.evt_block_time AS block_time,
    tc.creator AS dev
FROM 
    four_meme_multichain.tokenmanager2_evt_tokencreate tc
LEFT JOIN four_meme_multichain.tokenmanager2_evt_liquidityadded la ON tc.token = la.base
WHERE tc.chain = 'bnb' AND tc.evt_block_time >= (SELECT startDate FROM constants)

UNION ALL

SELECT
    token,
    0x0000000000000000000000000000000000000000 AS quote,
    evt_block_time AS block_time,
    creator AS dev
FROM 
    flap_bnb.portal_evt_tokencreated
WHERE evt_block_time >= (SELECT startDate FROM constants)