/*##############################################################################
# 1. Criação da tabela orcid_doi (relação pesquisador-publicação)
#################################################################################*/

-- 1A. Garantir uma tabela com author_id e Orcid
SELECT 
    author_id,
    orcid
INTO #authorid_unique
FROM [openalex_2025aug].[dbo].[author]
WHERE orcid IS NOT NULL 
  AND orcid <> '';
CREATE CLUSTERED INDEX idx_temp_orcid ON #authorid_unique (orcid);

-- 1B. Mapear país por autor
SELECT 
    au.orcid,
    inst.country_iso_alpha2_code AS country
INTO #orcid_author_country_raw
FROM #authorid_unique AS au
LEFT JOIN [openalex_2025aug].[dbo].[author_last_known_institution] AS ali
    ON au.author_id = ali.author_id
LEFT JOIN [openalex_2025aug].[dbo].[institution] AS inst
    ON ali.last_known_institution_id = inst.institution_id;

-- Desduplicar país por autor 
WITH CountryFrequencies AS (
    -- Etapa A: Calcula a frequência de cada país para cada ORCID
    SELECT 
        orcid,
        country,
        COUNT(*) AS freq
    FROM #orcid_author_country_raw
    WHERE orcid IS NOT NULL
    GROUP BY orcid, country
),
RankedCountries AS (
    -- Etapa B: Cria o ranking baseado na frequência calculada acima
    SELECT 
        orcid,
        country,
        ROW_NUMBER() OVER(
            PARTITION BY orcid 
            ORDER BY 
                (CASE WHEN country IS NULL THEN 0 ELSE 1 END) DESC, -- Prioriza não-nulos
                freq DESC,                                          -- Maior frequência primeiro
                country ASC                                         -- Desempate alfabético
        ) AS rnk
    FROM CountryFrequencies
)
SELECT 
    orcid, 
    country
INTO #orcid_country_final
FROM RankedCountries
WHERE rnk = 1;

CREATE UNIQUE CLUSTERED INDEX UX_orcid_final ON #orcid_country_final (orcid);

-- 1C. Garantir o par work_id-DOI (dois duplicados)
SELECT 
    w.doi,
    w.work_id,
    w.pub_year,
    w.work_type_id,
    w.n_cits,
    CASE 
        WHEN c.macro_cluster_id = 3  THEN 2
        WHEN c.macro_cluster_id = 4  THEN 4
        WHEN c.macro_cluster_id = 16 THEN 5
        ELSE mcmf.main_field_id 
    END AS main_field_id
INTO #workid_doi
FROM [openalex_2025aug].[dbo].[work] AS w
LEFT JOIN [openalex_2025aug_classification].[dbo].[clustering] AS c 
    ON w.work_id = c.work_id
LEFT JOIN [openalex_2025aug_classification].[dbo].[macro_cluster_main_field] AS mcmf 
    ON c.macro_cluster_id = mcmf.macro_cluster_id
WHERE w.doi IS NOT NULL 
  AND w.doi <> '';

CREATE CLUSTERED INDEX idx_temp_work_doi ON #workid_doi (doi);

-- 1D. Remover linhas completamente iguais
WITH CTE_RemoverDuplicados AS (
    SELECT 
        *, 
        ROW_NUMBER() OVER (
            PARTITION BY doi, work_id, pub_year, work_type_id, n_cits, main_field_id 
            ORDER BY (SELECT NULL)
        ) AS NumeroLinha
    FROM #workid_doi
)
DELETE FROM CTE_RemoverDuplicados
WHERE NumeroLinha > 1;

-- 1E. Remover duplicações
SELECT 
    doi,
    work_id,
	pub_year,
    work_type_id,
    total_n_cits AS n_cits,
    main_field_id
INTO #workid_doi_unique
FROM (
    SELECT 
        doi,
        work_id,
		pub_year,
		work_type_id,
        main_field_id,        
        
        SUM(n_cits) OVER(PARTITION BY doi) as total_n_cits,
        
        ROW_NUMBER() OVER(
            PARTITION BY doi 
            ORDER BY n_cits DESC, work_id ASC
        ) as rank_cits
    FROM #workid_doi
) AS subquery
WHERE rank_cits = 1; 

CREATE INDEX idx_unique_doi ON #workid_doi_unique(doi);

-- 1F. Filtrar os DOIs por ano e tipologia
SELECT *
INTO #workid_doi_unique_filtrada
FROM #workid_doi_unique
WHERE pub_year >= 1975 
  AND work_type_id IN (26, 34);

CREATE CLUSTERED INDEX IX_WorkID_Filtrada ON #workid_doi_unique_filtrada (work_type_id, pub_year);


--1G. Criar a tabela permanente orcid_doi (filtro 1975 e type article e review) 
SELECT DISTINCT
    A.orcid,
    W.doi
INTO orcid_doi
FROM openalex_2025aug.dbo.work_author WA
INNER JOIN #workid_doi_unique_filtrada W 
    ON WA.work_id = W.work_id
INNER JOIN #authorid_unique A 
    ON WA.author_id = A.author_id
WHERE A.orcid IS NOT NULL 
  AND W.doi IS NOT NULL;

CREATE CLUSTERED INDEX IX_orcid_doi_main ON orcid_doi(orcid, doi);
CREATE INDEX IX_orcid_doi_reverse ON orcid_doi(doi, orcid);

SELECT TOP 10 *FROM #orcid_doi

-- 1H. Calcular a quantidade de DOIs (p) por Orcid
SELECT 
    orcid, 
    COUNT(doi) AS p
INTO 
    #orcid_p
FROM 
    orcid_doi
GROUP BY 
    orcid;
CREATE CLUSTERED INDEX IX_orcid_p_orcid ON #orcid_p(orcid);



/*#######################################################################
# 2. Criação da tabela orcid_profile 
########################################################################*/

-- 2A. Tabela temporária para contar leitores no Mendeley (desempate do o main_field)
SELECT 
    doi, 
    SUM(reader_count) AS mr 
INTO #mendeley_doi_unique
FROM mendeley..[2025jul_pub] 
WHERE doi IS NOT NULL
GROUP BY doi;

-- 2B. Agrupamento base com as métricas necessárias para desempate
SELECT 
    OD.orcid,
    W.main_field_id,
    COUNT(W.doi) AS p,
    SUM(CAST(W.n_cits AS BIGINT)) AS n_cits,
    SUM(CAST(ISNULL(M.mr, 0) AS BIGINT)) AS n_mr,
    MAX(W.pub_year) AS last_year
INTO #base_metrics
FROM orcid_doi OD
INNER JOIN #workid_doi_unique_filtrada W ON OD.doi = W.doi
LEFT JOIN #mendeley_doi_unique M ON W.doi = M.doi
WHERE W.main_field_id IS NOT NULL
GROUP BY OD.orcid, W.main_field_id;

CREATE CLUSTERED INDEX idx_base_orcid ON #base_metrics(orcid);

-- 2C. Criar tabela como main_field desduplicado 
SELECT 
    orcid,
    p,
    n_cits,
    n_mr,
    last_year, 
    main_field_id 
INTO #orcid_main_field_desduplicada
FROM (
    SELECT 
        *,

        ROW_NUMBER() OVER (
            PARTITION BY orcid 
            ORDER BY 
                p DESC,        -- 1) Maior número de publicações
                n_cits DESC,   -- 2) Maior número de citações
                n_mr DESC,     -- 3) Maior valor de MR
                last_year DESC -- 4) Data mais recente
        ) AS rank_prioridade
    FROM #base_metrics
) AS sub
WHERE rank_prioridade = 1; 

CREATE CLUSTERED INDEX IX_desduplicada_orcid ON #orcid_main_field_desduplicada(orcid);

-- 2D. Consolida a tabela permanente orcdid_profile 
SELECT 
    id.orcid,
    geo.country,
    mf.main_field_id AS main_field,
    MIN(pub.pub_year) AS f_pub_year,
    MAX(pub.pub_year) AS l_pub_year
INTO orcid_profile

FROM orcdi_doi AS id
-- Busca o país consolidado (1:1 por ORCID)
LEFT JOIN #orcid_country_final AS geo 
    ON id.orcid = geo.orcid
-- Busca o campo principal (main_field)
LEFT JOIN #orcid_main_field_desduplicada AS mf 
    ON id.orcid = mf.orcid
-- Busca os DOIs associados a cada ORCID
LEFT JOIN orcid_doi AS od 
    ON id.orcid = od.orcid
-- Busca os anos de publicação para esses DOIs (filtro 1975+)
LEFT JOIN #workid_doi_unique_filtrada AS pub 
    ON od.doi = pub.doi
GROUP BY 
    id.orcid, 
    geo.country, 
    mf.main_field_id;

CREATE CLUSTERED INDEX IX_orcid_profile_1975_main ON orcid_profile (orcid);
CREATE INDEX IX_orcid_profile_country ON orcid_profile (country);



/*########################################################################################################
# 3. Normalização DOIs na Altmetric 
##########################################################################################################*/

SELECT 
    cit.doi,
    SUM(cnt.twitter) AS x,
	SUM(cnt.bluesky) AS bsky,
    SUM(cnt.facebook) AS fb,
    SUM(cnt.news) AS n,
    SUM(cnt.blog) AS b,
	SUM(cnt.podcast) AS pod,
    SUM(cnt.reddit) AS rd,
    SUM(cnt.video) AS v,
    SUM(cnt.wikipedia) AS w,
    SUM(cnt.policy) AS pol,
    SUM(cnt.patent) AS pat,
    SUM(cnt.f1000) AS f1000,
    SUM(cnt.guideline) AS cg,
	SUM(cnt.peer_review) AS pr

INTO #altmetric_doi_unique
FROM altmetric_2026feb..pub_citation AS cit
INNER JOIN altmetric_2026feb..pub_counts AS cnt
    ON cit.record_id = cnt.record_id 
    AND cit.folder = cnt.folder
WHERE cit.doi IS NOT NULL
GROUP BY cit.doi;


/*################################################################################
# 4. Normalização DOIs no Mendeley
################################################################################*/

SELECT 
    doi, 
    SUM(reader_count) AS mr 
INTO #mendeley_doi_unique
FROM mendeley..[2025jul_pub] 
WHERE doi IS NOT NULL
GROUP BY doi;


/*#########################################################################
# 5. Criação da tabela orcid_metrics
##########################################################################*/

-- 5A. Unir as menções na Altmetric e leitores no Mendeley em uma única tabela
SELECT 
    ISNULL(a.doi, m.doi) AS doi, -- Garante o DOI de qualquer uma das fontes
    ISNULL(a.x, 0) AS x,
    ISNULL(a.bsky, 0) AS bsky,
    ISNULL(a.fb, 0) AS fb,
    ISNULL(a.n, 0) AS n,
    ISNULL(a.b, 0) AS b,
    ISNULL(a.pod, 0) AS pod,
    ISNULL(a.rd, 0) AS rd,
    ISNULL(a.v, 0) AS v,
    ISNULL(a.w, 0) AS w,
    ISNULL(a.pol, 0) AS pol,
    ISNULL(a.pat, 0) AS pat,
    ISNULL(a.f1000, 0) AS f1000,
    ISNULL(a.cg, 0) AS cg,
    ISNULL(a.pr, 0) AS pr, 
    ISNULL(m.mr, 0) AS mr   
INTO #doi_mentions_mr
FROM [#altmetric_doi_unique] a
FULL OUTER JOIN [#mendeley_doi_unique] m ON a.doi = m.doi;

CREATE CLUSTERED INDEX IX_doi_mentions ON #doi_mentions_mr(doi);

-- 5B. Consolidar as metricas por Orcid
---- Coleta a lista base de ORCIDs 
BaseOrcids AS (
    SELECT orcid 
    FROM orcid_profile
),

---- Coleta a quantidade de publicações (p)
Publicacoes AS (
    SELECT orcid, p 
    FROM [#orcid_p]
),

---- Calcula o total de citações (cit)
Citacoes AS (
    SELECT 
        t1.orcid, 
        SUM(CAST(t2.n_cits AS BIGINT)) AS cit
    FROM orcid_doi t1
    JOIN [#workid_doi_unique_filtrada] t2 ON t1.doi = t2.doi
    GROUP BY t1.orcid
),

---- Calcula Publicacoes com mencao (pm)
PresenceMetric AS (
    SELECT 
        t1.orcid, 
        COUNT(DISTINCT t1.doi) AS pm
    FROM orcid_doi t1
    JOIN [#altmetric_doi_unique] t2 ON t1.doi = t2.doi
    WHERE (
        t2.x > 0 OR t2.bsky > 0 OR t2.fb > 0 OR t2.n > 0 OR t2.b > 0 OR 
        t2.pod > 0 OR t2.rd > 0 OR t2.v > 0 OR t2.w > 0 OR t2.pol > 0 OR 
        t2.pat > 0 OR t2.f1000 > 0 OR t2.cg > 0 OR t2.pr > 0 
    )
    GROUP BY t1.orcid
),

---- Soma as menções específicas
MencoesSoma AS (
    SELECT 
        t1.orcid,
        SUM(t2.x) AS x, 
        SUM(t2.bsky) AS bsky, 
        SUM(t2.fb) AS fb, 
        SUM(t2.n) AS n, 
        SUM(t2.b) AS b, 
        SUM(t2.pod) AS pod, 
        SUM(t2.rd) AS rd, 
        SUM(t2.v) AS v, 
        SUM(t2.w) AS w, 
        SUM(t2.pol) AS pol, 
        SUM(t2.pat) AS pat, 
        SUM(t2.f1000) AS f1000, 
        SUM(t2.cg) AS cg,
		SUM(t2.pr) AS pr,
        SUM(t2.mr) AS mr

	FROM orcid_doi t1
    JOIN #doi_mentions_mr t2 ON t1.doi = t2.doi
    GROUP BY t1.orcid
)

---- Consolidação Final
SELECT 
    b.orcid,
    ISNULL(p.p, 0) AS p,
    ISNULL(c.cit, 0) AS cit,
    ISNULL(pm.pm, 0) AS pm,
    ISNULL(m.x, 0) AS x,
    ISNULL(m.bsky, 0) AS bsky,
    ISNULL(m.fb, 0) AS fb,
    ISNULL(m.n, 0) AS n,
    ISNULL(m.b, 0) AS b,
    ISNULL(m.pod, 0) AS pod,
    ISNULL(m.rd, 0) AS rd,
    ISNULL(m.v, 0) AS v,
    ISNULL(m.w, 0) AS w,
    ISNULL(m.pol, 0) AS pol,
    ISNULL(m.pat, 0) AS pat,
    ISNULL(m.f1000, 0) AS f1000,
    ISNULL(m.cg, 0) AS cg,
	ISNULL(m.pr, 0) AS pr,
    ISNULL(m.mr, 0) AS mr
INTO orcid_metrics
FROM BaseOrcids b
LEFT JOIN Publicacoes p ON b.orcid = p.orcid
LEFT JOIN Citacoes c ON b.orcid = c.orcid
LEFT JOIN PresenceMetric pm ON b.orcid = pm.orcid
LEFT JOIN MencoesSoma m ON b.orcid = m.orcid;




/*#####################################################################
# 6. Criação da amostra de 10% da base total (786.968 pesquisadores)
#######################################################################*/

--6A. Amostra estratificada com exatamente 786.968 de linhas (Excluindo NULLs)
WITH RankedData AS (
    SELECT 
        orcid,
        country,
        main_field,
        f_pub_year,
        l_pub_year,
        -- Ordenação aleatória dentro de cada estrato
        ROW_NUMBER() OVER(PARTITION BY main_field ORDER BY NEWID()) AS rnk_stratum,
        -- Tamanho total de cada estrato (após filtro WHERE)
        COUNT(*) OVER(PARTITION BY main_field) AS total_stratum,
        -- Total global de registros não nulos
        COUNT(*) OVER() AS total_global
    FROM #orcid_profile
    WHERE main_field IS NOT NULL 
),
CalculatedWeights AS (
    SELECT 
        *,
        -- Posição relativa para manter a proporção no TOP N
        CAST(rnk_stratum AS FLOAT) / total_stratum AS relative_pos
    FROM RankedData
)
SELECT TOP 786968
    orcid,
    country,
    main_field,
    f_pub_year,
    l_pub_year
INTO #orcid_profile_sample700k
FROM CalculatedWeights
ORDER BY relative_pos; 


-- 6B. Criar a tabela com o par orcid_doi da amostra
SELECT 
    sample.orcid,
    od.doi
INTO #orcid_doi_sample700k
FROM #orcid_profile_sample700k AS sample
INNER JOIN orcid_doi AS od 
    ON sample.orcid = od.orcid;

CREATE CLUSTERED INDEX IX_sample_doi_orcid ON #orcid_doi_sample700k (orcid);
CREATE INDEX IX_sample_doi_val ON #orcid_doi_sample700k (doi);


-- 6C. Criar a tabela orcdi_metrics da amostra
WITH UniqueDOIs AS (
    SELECT DISTINCT doi 
    FROM #orcid_doi_sample700k
    WHERE doi IS NOT NULL
)

SELECT 
    u.doi,
    ISNULL(m.x, 0) AS x,
    ISNULL(m.bsky, 0) AS bsky,
    ISNULL(m.fb, 0) AS fb,
    ISNULL(m.n, 0) AS n,
    ISNULL(m.b, 0) AS b,
    ISNULL(m.pod, 0) AS pod,
    ISNULL(m.rd, 0) AS rd,
    ISNULL(m.v, 0) AS v,
    ISNULL(m.w, 0) AS w,
    ISNULL(m.pol, 0) AS pol,
    ISNULL(m.pat, 0) AS pat,
    ISNULL(m.f1000, 0) AS f1000,
    ISNULL(m.cg, 0) AS cg,
    ISNULL(m.pr, 0) AS pr,
    ISNULL(m.mr, 0) AS mr
INTO 
    #doi_mentions_mr_sample700k
FROM 
    UniqueDOIs u
LEFT JOIN 
    doi_mentions_mr m ON u.doi = m.doi;

CREATE CLUSTERED INDEX IX_Final_DOI ON #doi_mentions_mr_sample700k(doi);

-- Consolidar metricas por orcid da amostra
SELECT 
    metrics.*
INTO 
    #orcid_metrics_sample700k
FROM 
    #orcid_metrics AS metrics
WHERE 
    EXISTS (
        SELECT 1 
        FROM #orcid_profile_sample700k AS profile 
        WHERE profile.orcid = metrics.orcid
    );

CREATE CLUSTERED INDEX IX_MetricSample_ORCID ON #orcid_metrics_sample700k(orcid);
