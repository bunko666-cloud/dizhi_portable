-- dizhi_portable 0.1.0 — 3-Way Oracle Verification on PostgreSQL 19.0
-- Compares:
--   Way 1: dizhi_rust (Rust/pgrx dizhi 0.1.0)
--   Way 2: dp_std     (dizhi_portable 0.1.0 standalone SQL)
--   Way 3: dp_tle     (dizhi_portable 0.1.0 via pg_tle)
\set ON_ERROR_STOP on
\pset pager off

BEGIN;
SET LOCAL statement_timeout = '60s';
SET LOCAL temp_file_limit = '256MB';

CREATE TEMP TABLE oracle_summary (
    category text NOT NULL,
    fn_name text NOT NULL,
    total_vectors integer NOT NULL,
    exact_matches integer NOT NULL,
    mismatches integer NOT NULL,
    sample_diff text
);

CREATE TEMP TABLE oracle_failures (
    id serial PRIMARY KEY,
    category text,
    fn_name text,
    case_desc text,
    rust_val text,
    std_val text,
    tle_val text
);

-- =========================================================================
-- 1. Catalog & Attribute Parity Check (pg_proc)
-- =========================================================================
\echo === 1. Catalog & Attribute Parity (pg_proc) ===
SELECT
    n.nspname AS schema_name,
    count(*) AS fn_count,
    count(*) FILTER (WHERE p.provolatile = 'i') AS immutable_cnt,
    count(*) FILTER (WHERE p.proparallel = 's') AS parallel_safe_cnt,
    count(*) FILTER (WHERE p.proisstrict) AS strict_cnt
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname IN ('dizhi_rust', 'dp_std', 'dp_tle')
  AND p.proname LIKE 'dizhi\_%'
GROUP BY n.nspname
ORDER BY n.nspname;

DO $$
DECLARE
    v_cnt integer;
    v_diff integer;
    v_ext_dep integer;
    v_s text;
BEGIN
    FOREACH v_s IN ARRAY ARRAY['dizhi_rust', 'dp_std', 'dp_tle'] LOOP
        SELECT count(*) INTO v_cnt
        FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = v_s AND p.proname LIKE 'dizhi\_%'
          AND p.provolatile = 'i' AND p.proparallel = 's' AND p.proisstrict;
        IF v_cnt <> 19 THEN
            INSERT INTO oracle_failures(category, fn_name, case_desc, rust_val, std_val, tle_val)
            VALUES ('catalog', v_s, 'expected 19 IMMUTABLE/PARALLEL SAFE/STRICT functions', '19', v_cnt::text, v_cnt::text);
        END IF;
    END LOOP;

    WITH f AS (
        SELECT n.nspname, p.proname,
               pg_get_function_arguments(p.oid) AS args,
               pg_get_function_result(p.oid) AS res,
               p.provolatile, p.proparallel, p.proisstrict
        FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname IN ('dizhi_rust', 'dp_std', 'dp_tle')
          AND p.proname LIKE 'dizhi\_%'
    )
    SELECT count(*) INTO v_diff
    FROM f r
    JOIN f s ON s.proname = r.proname AND s.nspname IN ('dp_std', 'dp_tle')
    WHERE r.nspname = 'dizhi_rust'
      AND (r.args, r.res, r.provolatile, r.proparallel, r.proisstrict)
          IS DISTINCT FROM (s.args, s.res, s.provolatile, s.proparallel, s.proisstrict);

    IF v_diff <> 0 THEN
        INSERT INTO oracle_failures(category, fn_name, case_desc, rust_val, std_val, tle_val)
        VALUES ('catalog', 'signature_diff', 'pg_proc signature/attribute mismatch', '0', v_diff::text, v_diff::text);
    END IF;

    -- External dependency check (dp_std and dp_tle must depend only on pg_catalog)
    SELECT count(*) INTO v_ext_dep
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    JOIN pg_depend d ON d.objid = p.oid AND d.classid = 'pg_proc'::regclass
    JOIN pg_proc dp ON d.refobjid = dp.oid AND d.refclassid = 'pg_proc'::regclass
    JOIN pg_namespace dn ON dn.oid = dp.pronamespace
    WHERE n.nspname IN ('dp_std', 'dp_tle')
      AND dn.nspname NOT IN ('pg_catalog', n.nspname);

    IF v_ext_dep <> 0 THEN
        INSERT INTO oracle_failures(category, fn_name, case_desc, rust_val, std_val, tle_val)
        VALUES ('catalog', 'external_deps', 'portable depends on non-pg_catalog functions', '0', v_ext_dep::text, v_ext_dep::text);
    END IF;

    INSERT INTO oracle_summary VALUES ('catalog', 'pg_proc_parity', 3, CASE WHEN v_diff = 0 AND v_ext_dep = 0 THEN 3 ELSE 0 END, v_diff + v_ext_dep, NULL);
END $$;

-- =========================================================================
-- 2. Functional 3-Way Oracle Across All 16 Functions (1,500+ vectors)
-- =========================================================================
\echo === 2. Running 3-Way Oracle Vectors ===

DO $$
DECLARE
    v_tot integer;
    v_ok integer;
    v_bad integer;
    v_r text;
    v_s text;
    v_t text;
    v_i integer;
    v_sc integer;
    v_rec record;
BEGIN
    -- ---- 2.1 dizhi_allocate_exact (160 vectors) ----
    v_tot := 0; v_ok := 0; v_bad := 0;
    FOR v_rec IN
        SELECT total, weights, sc FROM (VALUES
            (100::numeric, ARRAY[1,1,1]::numeric[], 0),
            (-100::numeric, ARRAY[1,1,1]::numeric[], 0),
            (100::numeric, ARRAY[1,2,3]::numeric[], 2),
            (1000::numeric, ARRAY[1,2,3]::numeric[], 0),
            (100::numeric, ARRAY[0,1,1]::numeric[], 0),
            (-100::numeric, ARRAY[0,1,1]::numeric[], 2),
            (0::numeric, ARRAY[1,2,3]::numeric[], 2),
            (0.001::numeric, ARRAY[1,2,3]::numeric[], 0),
            (-0.001::numeric, ARRAY[1,2,3]::numeric[], 0),
            (1000::numeric, ARRAY[0.15,0.35,0.50]::numeric[], 0),
            (1::numeric, ARRAY[1,1,1]::numeric[], 6),
            (9999999999999::numeric, ARRAY[1,3,7,11,13]::numeric[], 2),
            (-9999999999999.99::numeric, ARRAY[1,3,7,11,13]::numeric[], 2),
            (10::numeric, ARRAY[1,1,1,1,1,1,1]::numeric[], 0),
            (10::numeric, ARRAY[1,1,1,1,1,1,1]::numeric[], 3),
            (123.4567::numeric, ARRAY[0.001, 0.002, 0.003, 0.004]::numeric[], 2),
            (100::numeric, ARRAY[1]::numeric[], 0),
            (100::numeric, ARRAY[0,0,5,0]::numeric[], 4),
            (7::numeric, ARRAY[1,1,1,1,1]::numeric[], 0),
            (-7::numeric, ARRAY[1,1,1,1,1]::numeric[], 0)
        ) AS t(total, weights, sc)
        UNION ALL
        SELECT (g * 13.73 - 500)::numeric, ARRAY[3, 7, 11, 13, 17]::numeric[], (g % 7)
        FROM generate_series(1, 140) g
    LOOP
        v_tot := v_tot + 1;
        v_r := dizhi_rust.dizhi_allocate_exact(v_rec.total, v_rec.weights, v_rec.sc)::text;
        v_s := dp_std.dizhi_allocate_exact(v_rec.total, v_rec.weights, v_rec.sc)::text;
        v_t := dp_tle.dizhi_allocate_exact(v_rec.total, v_rec.weights, v_rec.sc)::text;
        IF v_r = v_s AND v_r = v_t THEN
            v_ok := v_ok + 1;
        ELSE
            v_bad := v_bad + 1;
            INSERT INTO oracle_failures(category, fn_name, case_desc, rust_val, std_val, tle_val)
            VALUES ('oracle', 'dizhi_allocate_exact', format('total=%s w=%s sc=%s', v_rec.total, v_rec.weights, v_rec.sc), v_r, v_s, v_t);
        END IF;
    END LOOP;
    INSERT INTO oracle_summary VALUES ('oracle', 'dizhi_allocate_exact', v_tot, v_ok, v_bad, NULL);

    -- ---- 2.2 dizhi_allocate_equal (120 vectors) ----
    v_tot := 0; v_ok := 0; v_bad := 0;
    FOR v_rec IN
        SELECT total, parts, sc FROM (VALUES
            (100::numeric, 3, 0),
            (-100::numeric, 3, 0),
            (100::numeric, 3, 2),
            (0::numeric, 5, 2),
            (1::numeric, 7, 6),
            (9999999999999::numeric, 11, 2),
            (-9999999999999.555::numeric, 6, 2),
            (100::numeric, 1, 0),
            (0.004::numeric, 3, 0),
            (0.005::numeric, 3, 2)
        ) AS t(total, parts, sc)
        UNION ALL
        SELECT (g * 19.37 - 800)::numeric, (1 + (g % 13)), (g % 7)
        FROM generate_series(1, 110) g
    LOOP
        v_tot := v_tot + 1;
        v_r := dizhi_rust.dizhi_allocate_equal(v_rec.total, v_rec.parts, v_rec.sc)::text;
        v_s := dp_std.dizhi_allocate_equal(v_rec.total, v_rec.parts, v_rec.sc)::text;
        v_t := dp_tle.dizhi_allocate_equal(v_rec.total, v_rec.parts, v_rec.sc)::text;
        IF v_r = v_s AND v_r = v_t THEN
            v_ok := v_ok + 1;
        ELSE
            v_bad := v_bad + 1;
            INSERT INTO oracle_failures(category, fn_name, case_desc, rust_val, std_val, tle_val)
            VALUES ('oracle', 'dizhi_allocate_equal', format('total=%s parts=%s sc=%s', v_rec.total, v_rec.parts, v_rec.sc), v_r, v_s, v_t);
        END IF;
    END LOOP;
    INSERT INTO oracle_summary VALUES ('oracle', 'dizhi_allocate_equal', v_tot, v_ok, v_bad, NULL);

    -- ---- 2.3 dizhi_round_half_even (160 vectors) ----
    v_tot := 0; v_ok := 0; v_bad := 0;
    FOR v_rec IN
        SELECT val, sc FROM (VALUES
            (0::numeric, 0), (0::numeric, 2), (0::numeric, -2),
            (-0.0001::numeric, 2), (-0.0001::numeric, 0), (-0.0001::numeric, -2),
            (0.5::numeric, 0), (1.5::numeric, 0), (2.5::numeric, 0), (3.5::numeric, 0),
            (-0.5::numeric, 0), (-1.5::numeric, 0), (-2.5::numeric, 0), (-3.5::numeric, 0),
            (1.25::numeric, 1), (1.35::numeric, 1), (-1.25::numeric, 1), (-1.35::numeric, 1),
            (125::numeric, -1), (135::numeric, -1), (-125::numeric, -1), (-135::numeric, -1),
            (250::numeric, -2), (350::numeric, -2), (-250::numeric, -2), (-350::numeric, -2),
            (500000::numeric, -6), (1500000::numeric, -6), (2500000::numeric, -6),
            (0.1234567890125::numeric, 12), (0.1234567890135::numeric, 12)
        ) AS t(val, sc)
        UNION ALL
        SELECT ((g - 65) * 0.5 + CASE WHEN g % 3 = 0 THEN 0.05 ELSE 0 END)::numeric, ((g % 19) - 6)
        FROM generate_series(1, 129) g
    LOOP
        v_tot := v_tot + 1;
        v_r := dizhi_rust.dizhi_round_half_even(v_rec.val, v_rec.sc)::text;
        v_s := dp_std.dizhi_round_half_even(v_rec.val, v_rec.sc)::text;
        v_t := dp_tle.dizhi_round_half_even(v_rec.val, v_rec.sc)::text;
        IF v_r = v_s AND v_r = v_t THEN
            v_ok := v_ok + 1;
        ELSE
            v_bad := v_bad + 1;
            INSERT INTO oracle_failures(category, fn_name, case_desc, rust_val, std_val, tle_val)
            VALUES ('oracle', 'dizhi_round_half_even', format('val=%s sc=%s', v_rec.val, v_rec.sc), v_r, v_s, v_t);
        END IF;
    END LOOP;
    INSERT INTO oracle_summary VALUES ('oracle', 'dizhi_round_half_even', v_tot, v_ok, v_bad, NULL);

    -- ---- 2.4 dizhi_round_tw_tax (100 vectors) ----
    v_tot := 0; v_ok := 0; v_bad := 0;
    FOR v_rec IN
        SELECT val FROM (VALUES
            (0::numeric), (-0.0::numeric), (0.4999999999::numeric), (0.5::numeric), (0.5000000001::numeric),
            (-0.4999999999::numeric), (-0.5::numeric), (-0.5000000001::numeric),
            (2.5::numeric), (-2.5::numeric), (3.5::numeric), (-3.5::numeric),
            (9223372036854775807::numeric), (-9223372036854775808::numeric),
            (9999999999999.5::numeric), (-9999999999999.5::numeric)
        ) AS t(val)
        UNION ALL
        SELECT ((g - 42) * 1.25)::numeric FROM generate_series(1, 84) g
    LOOP
        v_tot := v_tot + 1;
        v_r := dizhi_rust.dizhi_round_tw_tax(v_rec.val)::text;
        v_s := dp_std.dizhi_round_tw_tax(v_rec.val)::text;
        v_t := dp_tle.dizhi_round_tw_tax(v_rec.val)::text;
        IF v_r = v_s AND v_r = v_t THEN
            v_ok := v_ok + 1;
        ELSE
            v_bad := v_bad + 1;
            INSERT INTO oracle_failures(category, fn_name, case_desc, rust_val, std_val, tle_val)
            VALUES ('oracle', 'dizhi_round_tw_tax', format('val=%s', v_rec.val), v_r, v_s, v_t);
        END IF;
    END LOOP;
    INSERT INTO oracle_summary VALUES ('oracle', 'dizhi_round_tw_tax', v_tot, v_ok, v_bad, NULL);

    -- ---- 2.5 dizhi_tw_vat_split (130 vectors) ----
    v_tot := 0; v_ok := 0; v_bad := 0;
    FOR v_rec IN
        SELECT gross, rate FROM (VALUES
            (0::numeric, 0.05::numeric), (1::numeric, 0.05::numeric), (10::numeric, 0.05::numeric),
            (100::numeric, 0.05::numeric), (105::numeric, 0.05::numeric), (1050::numeric, 0.0500::numeric),
            (-1050::numeric, 0.05::numeric), (1050.5::numeric, 0.05::numeric), (-1050.5::numeric, 0.05::numeric),
            (1000::numeric, 0::numeric), (1000::numeric, 0.00::numeric), (1000::numeric, 0.10::numeric),
            (1000::numeric, 0.01::numeric), (99999999999::numeric, 0.05::numeric), (21::numeric, 0.05::numeric)
        ) AS t(gross, rate)
        UNION ALL
        SELECT (g * 37 - 1500)::numeric, (ARRAY[0.05, 0.00, 0.01, 0.02, 0.08, 0.10, 0.15, 0.20]::numeric[])[1 + (g % 8)]
        FROM generate_series(1, 115) g
    LOOP
        v_tot := v_tot + 1;
        v_r := dizhi_rust.dizhi_tw_vat_split(v_rec.gross, v_rec.rate)::text;
        v_s := dp_std.dizhi_tw_vat_split(v_rec.gross, v_rec.rate)::text;
        v_t := dp_tle.dizhi_tw_vat_split(v_rec.gross, v_rec.rate)::text;
        IF v_r = v_s AND v_r = v_t THEN
            v_ok := v_ok + 1;
        ELSE
            v_bad := v_bad + 1;
            INSERT INTO oracle_failures(category, fn_name, case_desc, rust_val, std_val, tle_val)
            VALUES ('oracle', 'dizhi_tw_vat_split', format('gross=%s rate=%s', v_rec.gross, v_rec.rate), v_r, v_s, v_t);
        END IF;
    END LOOP;
    INSERT INTO oracle_summary VALUES ('oracle', 'dizhi_tw_vat_split', v_tot, v_ok, v_bad, NULL);

    -- ---- 2.6 dizhi_tw_vat_add (130 vectors) ----
    v_tot := 0; v_ok := 0; v_bad := 0;
    FOR v_rec IN
        SELECT net, rate FROM (VALUES
            (0::numeric, 0.05::numeric), (1::numeric, 0.05::numeric), (10::numeric, 0.05::numeric),
            (100::numeric, 0.05::numeric), (1000::numeric, 0.0500::numeric), (-1000::numeric, 0.05::numeric),
            (1000.5::numeric, 0.05::numeric), (-1000.5::numeric, 0.05::numeric),
            (1000::numeric, 0::numeric), (1000::numeric, 0.00::numeric), (1000::numeric, 0.10::numeric),
            (99999999999::numeric, 0.05::numeric), (19::numeric, 0.05::numeric), (29::numeric, 0.05::numeric)
        ) AS t(net, rate)
        UNION ALL
        SELECT (g * 41 - 1500)::numeric, (ARRAY[0.05, 0.00, 0.01, 0.02, 0.08, 0.10, 0.15, 0.20]::numeric[])[1 + (g % 8)]
        FROM generate_series(1, 116) g
    LOOP
        v_tot := v_tot + 1;
        v_r := dizhi_rust.dizhi_tw_vat_add(v_rec.net, v_rec.rate)::text;
        v_s := dp_std.dizhi_tw_vat_add(v_rec.net, v_rec.rate)::text;
        v_t := dp_tle.dizhi_tw_vat_add(v_rec.net, v_rec.rate)::text;
        IF v_r = v_s AND v_r = v_t THEN
            v_ok := v_ok + 1;
        ELSE
            v_bad := v_bad + 1;
            INSERT INTO oracle_failures(category, fn_name, case_desc, rust_val, std_val, tle_val)
            VALUES ('oracle', 'dizhi_tw_vat_add', format('net=%s rate=%s', v_rec.net, v_rec.rate), v_r, v_s, v_t);
        END IF;
    END LOOP;
    INSERT INTO oracle_summary VALUES ('oracle', 'dizhi_tw_vat_add', v_tot, v_ok, v_bad, NULL);

    -- ---- 2.7 dizhi_tiered_fee & 2.8 dizhi_effective_rate (100 vectors each) ----
    v_tot := 0; v_ok := 0; v_bad := 0;
    FOR v_rec IN
        SELECT amt, b, r FROM (VALUES
            (0::numeric, ARRAY[590000,1330000,2660000,4980000]::numeric[], ARRAY[0.05,0.12,0.20,0.30,0.40]::numeric[]),
            (590000::numeric, ARRAY[590000,1330000,2660000,4980000]::numeric[], ARRAY[0.05,0.12,0.20,0.30,0.40]::numeric[]),
            (1330000::numeric, ARRAY[590000,1330000,2660000,4980000]::numeric[], ARRAY[0.05,0.12,0.20,0.30,0.40]::numeric[]),
            (5000000::numeric, ARRAY[590000,1330000,2660000,4980000]::numeric[], ARRAY[0.05,0.12,0.20,0.30,0.40]::numeric[]),
            (5000000::numeric, ARRAY[590000,1330000,2660000,4980000]::numeric[], ARRAY[0.05,0.12,0.20,0.30]::numeric[]),
            (100::numeric, ARRAY[50,100]::numeric[], ARRAY[0,0]::numeric[]),
            (123.456789::numeric, ARRAY[10.5, 50.25, 100.75]::numeric[], ARRAY[0.015, 0.025, 0.035, 0.045]::numeric[]),
            (1000000000000::numeric, ARRAY[1000000, 100000000]::numeric[], ARRAY[0.001, 0.0005, 0.0001]::numeric[])
        ) AS t(amt, b, r)
        UNION ALL
        SELECT (g * 75000.33)::numeric,
               ARRAY[590000, 1330000, 2660000, 4980000]::numeric[],
               CASE WHEN g % 2 = 0 THEN ARRAY[0.05,0.12,0.20,0.30,0.40]::numeric[] ELSE ARRAY[0.05,0.12,0.20,0.30]::numeric[] END
        FROM generate_series(1, 92) g
    LOOP
        v_tot := v_tot + 1;
        v_r := dizhi_rust.dizhi_tiered_fee(v_rec.amt, v_rec.b, v_rec.r)::text;
        v_s := dp_std.dizhi_tiered_fee(v_rec.amt, v_rec.b, v_rec.r)::text;
        v_t := dp_tle.dizhi_tiered_fee(v_rec.amt, v_rec.b, v_rec.r)::text;
        IF v_r = v_s AND v_r = v_t THEN
            v_ok := v_ok + 1;
        ELSE
            v_bad := v_bad + 1;
            INSERT INTO oracle_failures(category, fn_name, case_desc, rust_val, std_val, tle_val)
            VALUES ('oracle', 'dizhi_tiered_fee', format('amt=%s', v_rec.amt), v_r, v_s, v_t);
        END IF;
    END LOOP;
    INSERT INTO oracle_summary VALUES ('oracle', 'dizhi_tiered_fee', v_tot, v_ok, v_bad, NULL);

    v_tot := 0; v_ok := 0; v_bad := 0;
    FOR v_rec IN
        SELECT amt, b, r FROM (VALUES
            (0::numeric, ARRAY[590000,1330000,2660000,4980000]::numeric[], ARRAY[0.05,0.12,0.20,0.30,0.40]::numeric[]),
            (590000::numeric, ARRAY[590000,1330000,2660000,4980000]::numeric[], ARRAY[0.05,0.12,0.20,0.30,0.40]::numeric[]),
            (1330000::numeric, ARRAY[590000,1330000,2660000,4980000]::numeric[], ARRAY[0.05,0.12,0.20,0.30,0.40]::numeric[]),
            (5000000::numeric, ARRAY[590000,1330000,2660000,4980000]::numeric[], ARRAY[0.05,0.12,0.20,0.30,0.40]::numeric[]),
            (5000000::numeric, ARRAY[590000,1330000,2660000,4980000]::numeric[], ARRAY[0.05,0.12,0.20,0.30]::numeric[]),
            (100::numeric, ARRAY[50,100]::numeric[], ARRAY[0,0]::numeric[]),
            (123.456789::numeric, ARRAY[10.5, 50.25, 100.75]::numeric[], ARRAY[0.015, 0.025, 0.035, 0.045]::numeric[]),
            (1000000000000::numeric, ARRAY[1000000, 100000000]::numeric[], ARRAY[0.001, 0.0005, 0.0001]::numeric[])
        ) AS t(amt, b, r)
        UNION ALL
        SELECT (g * 75000.33)::numeric,
               ARRAY[590000, 1330000, 2660000, 4980000]::numeric[],
               CASE WHEN g % 2 = 0 THEN ARRAY[0.05,0.12,0.20,0.30,0.40]::numeric[] ELSE ARRAY[0.05,0.12,0.20,0.30]::numeric[] END
        FROM generate_series(1, 92) g
    LOOP
        v_tot := v_tot + 1;
        v_r := dizhi_rust.dizhi_effective_rate(v_rec.amt, v_rec.b, v_rec.r)::text;
        v_s := dp_std.dizhi_effective_rate(v_rec.amt, v_rec.b, v_rec.r)::text;
        v_t := dp_tle.dizhi_effective_rate(v_rec.amt, v_rec.b, v_rec.r)::text;
        IF v_r = v_s AND v_r = v_t THEN
            v_ok := v_ok + 1;
        ELSE
            v_bad := v_bad + 1;
            INSERT INTO oracle_failures(category, fn_name, case_desc, rust_val, std_val, tle_val)
            VALUES ('oracle', 'dizhi_effective_rate', format('amt=%s', v_rec.amt), v_r, v_s, v_t);
        END IF;
    END LOOP;
    INSERT INTO oracle_summary VALUES ('oracle', 'dizhi_effective_rate', v_tot, v_ok, v_bad, NULL);

    -- ---- 2.9 dizhi_pmt (100 vectors) ----
    v_tot := 0; v_ok := 0; v_bad := 0;
    FOR v_rec IN
        SELECT p, r, n, sc FROM (VALUES
            (0::numeric, 0.05::numeric, 12, 0),
            (0::numeric, 0::numeric, 12, 2),
            (100000::numeric, 0::numeric, 12, 0),
            (100000::numeric, 0::numeric, 12, 2),
            (100000::numeric, 0.06::numeric, 1, 2),
            (10000000::numeric, 0.02185::numeric, 360, 0),
            (10000000::numeric, 0.02185::numeric, 360, 2),
            (100000::numeric, 0.24::numeric, 60, 6),
            (500000::numeric, 0.0001::numeric, 120, 4),
            (1000000::numeric, 0.035::numeric, 1200, 2)
        ) AS t(p, r, n, sc)
        UNION ALL
        SELECT (g * 25000 + 1000.55)::numeric, ((g % 15) * 0.0125)::numeric, (ARRAY[1,3,6,12,24,36,60,120,240,360]::integer[])[1 + (g % 10)], (g % 7)
        FROM generate_series(1, 90) g
    LOOP
        v_tot := v_tot + 1;
        v_r := dizhi_rust.dizhi_pmt(v_rec.p, v_rec.r, v_rec.n, v_rec.sc)::text;
        v_s := dp_std.dizhi_pmt(v_rec.p, v_rec.r, v_rec.n, v_rec.sc)::text;
        v_t := dp_tle.dizhi_pmt(v_rec.p, v_rec.r, v_rec.n, v_rec.sc)::text;
        IF v_r = v_s AND v_r = v_t THEN
            v_ok := v_ok + 1;
        ELSE
            v_bad := v_bad + 1;
            INSERT INTO oracle_failures(category, fn_name, case_desc, rust_val, std_val, tle_val)
            VALUES ('oracle', 'dizhi_pmt', format('p=%s r=%s n=%s sc=%s', v_rec.p, v_rec.r, v_rec.n, v_rec.sc), v_r, v_s, v_t);
        END IF;
    END LOOP;
    INSERT INTO oracle_summary VALUES ('oracle', 'dizhi_pmt', v_tot, v_ok, v_bad, NULL);

    -- ---- 2.10 dizhi_amortize_summary (80 vectors) ----
    v_tot := 0; v_ok := 0; v_bad := 0;
    FOR v_rec IN
        SELECT p, r, n, sc FROM (VALUES
            (0::numeric, 0.05::numeric, 12, 0),
            (0::numeric, 0::numeric, 6, 2),
            (100000::numeric, 0::numeric, 12, 0),
            (100000::numeric, 0::numeric, 12, 2),
            (100000::numeric, 0.06::numeric, 1, 2),
            (100000.006::numeric, 0.06::numeric, 12, 2),
            (10000000::numeric, 0.02185::numeric, 360, 0),
            (10000000::numeric, 0.02185::numeric, 360, 2),
            (50000::numeric, 0.18::numeric, 24, 4),
            (100::numeric, 0.05::numeric, 36, 0)
        ) AS t(p, r, n, sc)
        UNION ALL
        SELECT (g * 17500 + 123.456)::numeric, ((g % 10) * 0.015)::numeric, (ARRAY[1,3,6,12,24,36,60,120]::integer[])[1 + (g % 8)], (g % 5)
        FROM generate_series(1, 70) g
    LOOP
        v_tot := v_tot + 1;
        v_r := dizhi_rust.dizhi_amortize_summary(v_rec.p, v_rec.r, v_rec.n, v_rec.sc)::text;
        v_s := dp_std.dizhi_amortize_summary(v_rec.p, v_rec.r, v_rec.n, v_rec.sc)::text;
        v_t := dp_tle.dizhi_amortize_summary(v_rec.p, v_rec.r, v_rec.n, v_rec.sc)::text;
        IF v_r = v_s AND v_r = v_t THEN
            v_ok := v_ok + 1;
        ELSE
            v_bad := v_bad + 1;
            INSERT INTO oracle_failures(category, fn_name, case_desc, rust_val, std_val, tle_val)
            VALUES ('oracle', 'dizhi_amortize_summary', format('p=%s r=%s n=%s sc=%s', v_rec.p, v_rec.r, v_rec.n, v_rec.sc), v_r, v_s, v_t);
        END IF;
    END LOOP;
    INSERT INTO oracle_summary VALUES ('oracle', 'dizhi_amortize_summary', v_tot, v_ok, v_bad, NULL);

    -- ---- 2.11 dizhi_amortize_period (100 vectors) ----
    v_tot := 0; v_ok := 0; v_bad := 0;
    FOR v_rec IN
        SELECT p, r, n, k, sc FROM (VALUES
            (0::numeric, 0.05::numeric, 12, 1, 0),
            (0::numeric, 0.05::numeric, 12, 12, 2),
            (100000::numeric, 0::numeric, 12, 1, 0),
            (100000::numeric, 0::numeric, 12, 12, 0),
            (100000::numeric, 0.06::numeric, 12, 1, 2),
            (100000::numeric, 0.06::numeric, 12, 6, 2),
            (100000::numeric, 0.06::numeric, 12, 12, 2),
            (10000000::numeric, 0.02185::numeric, 360, 1, 0),
            (10000000::numeric, 0.02185::numeric, 360, 180, 0),
            (10000000::numeric, 0.02185::numeric, 360, 360, 0)
        ) AS t(p, r, n, k, sc)
        UNION ALL
        SELECT (g * 12345.67)::numeric, ((g % 9) * 0.012)::numeric, 24, (1 + (g % 24)), (g % 5)
        FROM generate_series(1, 90) g
    LOOP
        v_tot := v_tot + 1;
        v_r := dizhi_rust.dizhi_amortize_period(v_rec.p, v_rec.r, v_rec.n, v_rec.k, v_rec.sc)::text;
        v_s := dp_std.dizhi_amortize_period(v_rec.p, v_rec.r, v_rec.n, v_rec.k, v_rec.sc)::text;
        v_t := dp_tle.dizhi_amortize_period(v_rec.p, v_rec.r, v_rec.n, v_rec.k, v_rec.sc)::text;
        IF v_r = v_s AND v_r = v_t THEN
            v_ok := v_ok + 1;
        ELSE
            v_bad := v_bad + 1;
            INSERT INTO oracle_failures(category, fn_name, case_desc, rust_val, std_val, tle_val)
            VALUES ('oracle', 'dizhi_amortize_period', format('p=%s r=%s n=%s k=%s sc=%s', v_rec.p, v_rec.r, v_rec.n, v_rec.k, v_rec.sc), v_r, v_s, v_t);
        END IF;
    END LOOP;
    INSERT INTO oracle_summary VALUES ('oracle', 'dizhi_amortize_period', v_tot, v_ok, v_bad, NULL);

    -- ---- 2.12 dizhi_npv (80 vectors) ----
    v_tot := 0; v_ok := 0; v_bad := 0;
    FOR v_rec IN
        SELECT r, cf FROM (VALUES
            (0::numeric, ARRAY[-100, 60, 60]::numeric[]),
            (-0.5::numeric, ARRAY[-100, 50]::numeric[]),
            (0.10::numeric, ARRAY[-1000, 300, 400, 500, 600]::numeric[]),
            (0.05::numeric, ARRAY[100]::numeric[]),
            (0.08::numeric, ARRAY[0, 0, 0]::numeric[]),
            (-0.99::numeric, ARRAY[-100, 1]::numeric[]),
            (0.123456::numeric, ARRAY[-50000, 12000, 15000, 18000, 21000, -5000, 30000]::numeric[]),
            (0.03::numeric, ARRAY[-1000000000000, 200000000000, 300000000000, 600000000000]::numeric[])
        ) AS t(r, cf)
        UNION ALL
        SELECT ((g - 10) * 0.025)::numeric,
               ARRAY[-1000 * g, 250 * g, 350 * g, 450 * g, 550 * g]::numeric[]
        FROM generate_series(1, 72) g
    LOOP
        v_tot := v_tot + 1;
        v_r := dizhi_rust.dizhi_npv(v_rec.r, v_rec.cf)::text;
        v_s := dp_std.dizhi_npv(v_rec.r, v_rec.cf)::text;
        v_t := dp_tle.dizhi_npv(v_rec.r, v_rec.cf)::text;
        IF v_r = v_s AND v_r = v_t THEN
            v_ok := v_ok + 1;
        ELSE
            v_bad := v_bad + 1;
            INSERT INTO oracle_failures(category, fn_name, case_desc, rust_val, std_val, tle_val)
            VALUES ('oracle', 'dizhi_npv', format('r=%s cf=%s', v_rec.r, v_rec.cf), v_r, v_s, v_t);
        END IF;
    END LOOP;
    INSERT INTO oracle_summary VALUES ('oracle', 'dizhi_npv', v_tot, v_ok, v_bad, NULL);

    -- ---- 2.13 dizhi_cagr (80 vectors) ----
    v_tot := 0; v_ok := 0; v_bad := 0;
    FOR v_rec IN
        SELECT b, e, y FROM (VALUES
            (100::numeric, 100::numeric, 5::numeric),
            (100::numeric, 200::numeric, 1::numeric),
            (100::numeric, 200::numeric, 2.5::numeric),
            (200::numeric, 100::numeric, 1::numeric),
            (1000::numeric, 1500::numeric, 0.5::numeric),
            (1000::numeric, 2500::numeric, 10::numeric),
            (0.001::numeric, 1000::numeric, 6::numeric),
            (1000000000::numeric, 1234567890::numeric, 3.75::numeric)
        ) AS t(b, e, y)
        UNION ALL
        SELECT (100 + g * 13)::numeric, (80 + g * 27.5)::numeric, (0.25 * (1 + (g % 20)))::numeric
        FROM generate_series(1, 72) g
    LOOP
        v_tot := v_tot + 1;
        v_r := dizhi_rust.dizhi_cagr(v_rec.b, v_rec.e, v_rec.y)::text;
        v_s := dp_std.dizhi_cagr(v_rec.b, v_rec.e, v_rec.y)::text;
        v_t := dp_tle.dizhi_cagr(v_rec.b, v_rec.e, v_rec.y)::text;
        IF v_r = v_s AND v_r = v_t THEN
            v_ok := v_ok + 1;
        ELSE
            v_bad := v_bad + 1;
            INSERT INTO oracle_failures(category, fn_name, case_desc, rust_val, std_val, tle_val)
            VALUES ('oracle', 'dizhi_cagr', format('b=%s e=%s y=%s', v_rec.b, v_rec.e, v_rec.y), v_r, v_s, v_t);
        END IF;
    END LOOP;
    INSERT INTO oracle_summary VALUES ('oracle', 'dizhi_cagr', v_tot, v_ok, v_bad, NULL);

    -- ---- 2.14 dizhi_tw_amount_upper (200 vectors) ----
    v_tot := 0; v_ok := 0; v_bad := 0;
    FOR v_rec IN
        SELECT amt FROM (VALUES
            (0::bigint), (1), (2), (9), (10), (11), (19), (20), (21), (99),
            (100), (101), (110), (111), (999),
            (1000), (1001), (1010), (1100), (1009), (1090), (1900), (9999),
            (10000), (10001), (10010), (10100), (11000), (100000), (100001), (100100),
            (1000000), (10000000), (99999999),
            (100000000), (100000001), (100000010), (100000100), (100001000), (100010000), (100100000), (101000000), (110000000),
            (1000000000000), (1000000000001), (1000000010000), (1000100000000), (1000100010001),
            (9999999999999999), (-9999999999999999), (-1), (-10), (-11), (-101), (-10001), (-100000001), (-1000000000001),
            (1234567890123456), (-1234567890123456), (5000000050000005)
        ) AS t(amt)
        UNION ALL
        SELECT ((g::bigint * 98765432101) % 9999999999999999) * CASE WHEN g % 3 = 0 THEN -1 ELSE 1 END
        FROM generate_series(1, 140) g
    LOOP
        v_tot := v_tot + 1;
        v_r := dizhi_rust.dizhi_tw_amount_upper(v_rec.amt);
        v_s := dp_std.dizhi_tw_amount_upper(v_rec.amt);
        v_t := dp_tle.dizhi_tw_amount_upper(v_rec.amt);
        IF v_r = v_s AND v_r = v_t THEN
            v_ok := v_ok + 1;
        ELSE
            v_bad := v_bad + 1;
            INSERT INTO oracle_failures(category, fn_name, case_desc, rust_val, std_val, tle_val)
            VALUES ('oracle', 'dizhi_tw_amount_upper', format('amt=%s', v_rec.amt), v_r, v_s, v_t);
        END IF;
    END LOOP;
    INSERT INTO oracle_summary VALUES ('oracle', 'dizhi_tw_amount_upper', v_tot, v_ok, v_bad, NULL);

    -- ---- 2.15 dizhi_reconcile_diff (80 vectors) ----
    v_tot := 0; v_ok := 0; v_bad := 0;
    FOR v_rec IN
        SELECT exp, act, tol FROM (VALUES
            (100::numeric, 100::numeric, 0::numeric),
            (100.00::numeric, 100.50::numeric, 0.50::numeric),
            (100.0::numeric, 100.00::numeric, 0::numeric),
            (100::numeric, 101::numeric, 0::numeric),
            (100::numeric, 99::numeric, 0::numeric),
            (100::numeric, 101::numeric, 0.99::numeric),
            (100::numeric, 99::numeric, 0.99::numeric),
            (-100.50::numeric, -100.00::numeric, 0.50::numeric),
            (-100.50::numeric, -101.00::numeric, 0.25::numeric),
            (0::numeric, 0.00::numeric, 0::numeric)
        ) AS t(exp, act, tol)
        UNION ALL
        SELECT (g * 10.25)::numeric, (g * 10.25 + (g % 7 - 3) * 0.33)::numeric, ((g % 4) * 0.50)::numeric
        FROM generate_series(1, 70) g
    LOOP
        v_tot := v_tot + 1;
        v_r := dizhi_rust.dizhi_reconcile_diff(v_rec.exp, v_rec.act, v_rec.tol)::text;
        v_s := dp_std.dizhi_reconcile_diff(v_rec.exp, v_rec.act, v_rec.tol)::text;
        v_t := dp_tle.dizhi_reconcile_diff(v_rec.exp, v_rec.act, v_rec.tol)::text;
        IF v_r = v_s AND v_r = v_t THEN
            v_ok := v_ok + 1;
        ELSE
            v_bad := v_bad + 1;
            INSERT INTO oracle_failures(category, fn_name, case_desc, rust_val, std_val, tle_val)
            VALUES ('oracle', 'dizhi_reconcile_diff', format('exp=%s act=%s tol=%s', v_rec.exp, v_rec.act, v_rec.tol), v_r, v_s, v_t);
        END IF;
    END LOOP;
    INSERT INTO oracle_summary VALUES ('oracle', 'dizhi_reconcile_diff', v_tot, v_ok, v_bad, NULL);

    -- ---- 2.16 dizhi_prorate_days (100 vectors) ----
    v_tot := 0; v_ok := 0; v_bad := 0;
    FOR v_rec IN
        SELECT amt, u, tot, sc FROM (VALUES
            (30000::numeric, 0, 30, 0),
            (30000::numeric, 15, 30, 0),
            (30000::numeric, 30, 30, 0),
            (30000::numeric, 35, 30, 0),
            (36600::numeric, 29, 366, 2),
            (36500::numeric, 28, 365, 2),
            (100::numeric, 1, 3, 6),
            (-100::numeric, 1, 2, 0),
            (100::numeric, 1, 2, 0),
            (999999999999.99::numeric, 183, 366, 2)
        ) AS t(amt, u, tot, sc)
        UNION ALL
        SELECT ((g - 30) * 1234.56)::numeric, (g % 40), (ARRAY[28,29,30,31,360,365,366]::integer[])[1 + (g % 7)], (g % 7)
        FROM generate_series(1, 90) g
    LOOP
        v_tot := v_tot + 1;
        v_r := dizhi_rust.dizhi_prorate_days(v_rec.amt, v_rec.u, v_rec.tot, v_rec.sc)::text;
        v_s := dp_std.dizhi_prorate_days(v_rec.amt, v_rec.u, v_rec.tot, v_rec.sc)::text;
        v_t := dp_tle.dizhi_prorate_days(v_rec.amt, v_rec.u, v_rec.tot, v_rec.sc)::text;
        IF v_r = v_s AND v_r = v_t THEN
            v_ok := v_ok + 1;
        ELSE
            v_bad := v_bad + 1;
            INSERT INTO oracle_failures(category, fn_name, case_desc, rust_val, std_val, tle_val)
            VALUES ('oracle', 'dizhi_prorate_days', format('amt=%s u=%s tot=%s sc=%s', v_rec.amt, v_rec.u, v_rec.tot, v_rec.sc), v_r, v_s, v_t);
        END IF;
    END LOOP;
    INSERT INTO oracle_summary VALUES ('oracle', 'dizhi_prorate_days', v_tot, v_ok, v_bad, NULL);
END $$;

-- =========================================================================
-- 3. Error Parity (SQLSTATE 22023) & STRICT NULL Parity
-- =========================================================================
\echo === 3. Error Parity (SQLSTATE 22023) & STRICT NULL Parity ===

DO $err$
DECLARE
    v_cases text[][] := ARRAY[
        ['alloc_exact empty weights',       $q$SELECT %s.dizhi_allocate_exact(100, ARRAY[]::numeric[])$q$],
        ['alloc_exact zero sum weights',    $q$SELECT %s.dizhi_allocate_exact(100, ARRAY[0,0]::numeric[])$q$],
        ['alloc_exact negative weight',     $q$SELECT %s.dizhi_allocate_exact(100, ARRAY[1,-1]::numeric[])$q$],
        ['alloc_exact NULL element',        $q$SELECT %s.dizhi_allocate_exact(100, ARRAY[1,NULL,2]::numeric[])$q$],
        ['alloc_exact scale -1',            $q$SELECT %s.dizhi_allocate_exact(100, ARRAY[1,2]::numeric[], -1)$q$],
        ['alloc_exact scale 7',             $q$SELECT %s.dizhi_allocate_exact(100, ARRAY[1,2]::numeric[], 7)$q$],
        ['alloc_exact NaN total',           $q$SELECT %s.dizhi_allocate_exact('NaN'::numeric, ARRAY[1,2]::numeric[])$q$],
        ['alloc_exact Inf weight',          $q$SELECT %s.dizhi_allocate_exact(100, ARRAY[1,'Infinity'::numeric])$q$],
        ['alloc_equal parts 0',             $q$SELECT %s.dizhi_allocate_equal(100, 0)$q$],
        ['alloc_equal parts -2',            $q$SELECT %s.dizhi_allocate_equal(100, -2)$q$],
        ['alloc_equal scale 7',             $q$SELECT %s.dizhi_allocate_equal(100, 3, 7)$q$],
        ['alloc_equal -Inf total',          $q$SELECT %s.dizhi_allocate_equal('-Infinity'::numeric, 3)$q$],
        ['round_he scale -7',               $q$SELECT %s.dizhi_round_half_even(1.5, -7)$q$],
        ['round_he scale 13',               $q$SELECT %s.dizhi_round_half_even(1.5, 13)$q$],
        ['round_he NaN',                    $q$SELECT %s.dizhi_round_half_even('NaN'::numeric, 2)$q$],
        ['round_tw_tax overflow',           $q$SELECT %s.dizhi_round_tw_tax(99999999999999999999::numeric)$q$],
        ['round_tw_tax NaN',                $q$SELECT %s.dizhi_round_tw_tax('NaN'::numeric)$q$],
        ['vat_split neg rate',              $q$SELECT %s.dizhi_tw_vat_split(100, -0.05)$q$],
        ['vat_split overflow',              $q$SELECT %s.dizhi_tw_vat_split(99999999999999999999::numeric, 0.05)$q$],
        ['vat_add neg rate',                $q$SELECT %s.dizhi_tw_vat_add(100, -0.01)$q$],
        ['vat_add overflow',                $q$SELECT %s.dizhi_tw_vat_add(9223372036854775800::numeric, 0.05)$q$],
        ['tiered_fee neg amount',           $q$SELECT %s.dizhi_tiered_fee(-1, ARRAY[100]::numeric[], ARRAY[0.1]::numeric[])$q$],
        ['tiered_fee empty brackets',       $q$SELECT %s.dizhi_tiered_fee(100, ARRAY[]::numeric[], ARRAY[]::numeric[])$q$],
        ['tiered_fee bad len',              $q$SELECT %s.dizhi_tiered_fee(100, ARRAY[100,200]::numeric[], ARRAY[0.1]::numeric[])$q$],
        ['tiered_fee non-asc brackets',     $q$SELECT %s.dizhi_tiered_fee(100, ARRAY[200,100]::numeric[], ARRAY[0.1,0.2]::numeric[])$q$],
        ['tiered_fee dup brackets',         $q$SELECT %s.dizhi_tiered_fee(100, ARRAY[100,100]::numeric[], ARRAY[0.1,0.2]::numeric[])$q$],
        ['tiered_fee zero bracket',         $q$SELECT %s.dizhi_tiered_fee(100, ARRAY[0,100]::numeric[], ARRAY[0.1,0.2]::numeric[])$q$],
        ['tiered_fee neg rate',             $q$SELECT %s.dizhi_tiered_fee(100, ARRAY[100]::numeric[], ARRAY[-0.1]::numeric[])$q$],
        ['tiered_fee NULL rate',            $q$SELECT %s.dizhi_tiered_fee(100, ARRAY[100]::numeric[], ARRAY[NULL]::numeric[])$q$],
        ['eff_rate neg amount',             $q$SELECT %s.dizhi_effective_rate(-1, ARRAY[100]::numeric[], ARRAY[0.1]::numeric[])$q$],
        ['pmt neg principal',               $q$SELECT %s.dizhi_pmt(-100, 0.05, 12)$q$],
        ['pmt neg rate',                    $q$SELECT %s.dizhi_pmt(100, -0.01, 12)$q$],
        ['pmt periods 0',                   $q$SELECT %s.dizhi_pmt(100, 0.05, 0)$q$],
        ['pmt periods 12001',               $q$SELECT %s.dizhi_pmt(100, 0.05, 12001)$q$],
        ['pmt scale 7',                     $q$SELECT %s.dizhi_pmt(100, 0.05, 12, 7)$q$],
        ['amort_sum neg principal',         $q$SELECT %s.dizhi_amortize_summary(-1, 0.05, 12)$q$],
        ['amort_per target 0',              $q$SELECT %s.dizhi_amortize_period(1000, 0.05, 12, 0)$q$],
        ['amort_per target > periods',      $q$SELECT %s.dizhi_amortize_period(1000, 0.05, 12, 13)$q$],
        ['npv rate -1',                     $q$SELECT %s.dizhi_npv(-1, ARRAY[-100, 200]::numeric[])$q$],
        ['npv rate -2',                     $q$SELECT %s.dizhi_npv(-2, ARRAY[-100, 200]::numeric[])$q$],
        ['npv empty cf',                    $q$SELECT %s.dizhi_npv(0.1, ARRAY[]::numeric[])$q$],
        ['npv NULL cf elem',                $q$SELECT %s.dizhi_npv(0.1, ARRAY[-100, NULL]::numeric[])$q$],
        ['cagr begin 0',                    $q$SELECT %s.dizhi_cagr(0, 100, 1)$q$],
        ['cagr end -10',                    $q$SELECT %s.dizhi_cagr(100, -10, 1)$q$],
        ['cagr years 0',                    $q$SELECT %s.dizhi_cagr(100, 200, 0)$q$],
        ['tw_upper > max',                  $q$SELECT %s.dizhi_tw_amount_upper(10000000000000000)$q$],
        ['tw_upper < min',                  $q$SELECT %s.dizhi_tw_amount_upper(-10000000000000000)$q$],
        ['reconcile neg tol',               $q$SELECT %s.dizhi_reconcile_diff(100, 100, -0.01)$q$],
        ['prorate neg used',                $q$SELECT %s.dizhi_prorate_days(100, -1, 30)$q$],
        ['prorate total 0',                 $q$SELECT %s.dizhi_prorate_days(100, 1, 0)$q$],
        ['prorate scale 7',                 $q$SELECT %s.dizhi_prorate_days(100, 1, 30, 7)$q$]
    ];
    v_i integer;
    v_r text; v_s text; v_t text;
    v_tot integer := 0; v_ok integer := 0; v_bad integer := 0;
BEGIN
    FOR v_i IN 1..array_length(v_cases, 1) LOOP
        v_tot := v_tot + 1;
        BEGIN EXECUTE format(v_cases[v_i][2], 'dizhi_rust'); v_r := 'NO_ERROR'; EXCEPTION WHEN OTHERS THEN v_r := SQLSTATE; END;
        BEGIN EXECUTE format(v_cases[v_i][2], 'dp_std');     v_s := 'NO_ERROR'; EXCEPTION WHEN OTHERS THEN v_s := SQLSTATE; END;
        BEGIN EXECUTE format(v_cases[v_i][2], 'dp_tle');     v_t := 'NO_ERROR'; EXCEPTION WHEN OTHERS THEN v_t := SQLSTATE; END;
        IF v_r = '22023' AND v_s = '22023' AND v_t = '22023' THEN
            v_ok := v_ok + 1;
        ELSE
            v_bad := v_bad + 1;
            INSERT INTO oracle_failures(category, fn_name, case_desc, rust_val, std_val, tle_val)
            VALUES ('error_parity', v_cases[v_i][1], v_cases[v_i][2], v_r, v_s, v_t);
        END IF;
    END LOOP;
    INSERT INTO oracle_summary VALUES ('error_parity', 'sqlstate_22023', v_tot, v_ok, v_bad, NULL);
END $err$;

DO $nul$
DECLARE
    v_null_stmts text[] := ARRAY[
        $q$SELECT %s.dizhi_allocate_exact(NULL, ARRAY[1,2]::numeric[])::text$q$,
        $q$SELECT %s.dizhi_allocate_equal(NULL, 3)::text$q$,
        $q$SELECT %s.dizhi_round_half_even(NULL, 2)::text$q$,
        $q$SELECT %s.dizhi_round_tw_tax(NULL)::text$q$,
        $q$SELECT %s.dizhi_tw_vat_split(NULL)::text$q$,
        $q$SELECT %s.dizhi_tw_vat_add(NULL)::text$q$,
        $q$SELECT %s.dizhi_tiered_fee(NULL, ARRAY[100]::numeric[], ARRAY[0.1]::numeric[])::text$q$,
        $q$SELECT %s.dizhi_effective_rate(NULL, ARRAY[100]::numeric[], ARRAY[0.1]::numeric[])::text$q$,
        $q$SELECT %s.dizhi_pmt(NULL, 0.05, 12)::text$q$,
        $q$SELECT %s.dizhi_amortize_summary(NULL, 0.05, 12)::text$q$,
        $q$SELECT %s.dizhi_amortize_period(NULL, 0.05, 12, 1)::text$q$,
        $q$SELECT %s.dizhi_npv(NULL, ARRAY[-100, 200]::numeric[])::text$q$,
        $q$SELECT %s.dizhi_cagr(NULL, 200, 1)::text$q$,
        $q$SELECT %s.dizhi_tw_amount_upper(NULL)::text$q$,
        $q$SELECT %s.dizhi_reconcile_diff(NULL, 100)::text$q$,
        $q$SELECT %s.dizhi_prorate_days(NULL, 15, 30)::text$q$
    ];
    v_i integer;
    v_r text; v_s text; v_t text;
    v_tot integer := 0; v_ok integer := 0; v_bad integer := 0;
BEGIN
    FOR v_i IN 1..array_length(v_null_stmts, 1) LOOP
        v_tot := v_tot + 1;
        EXECUTE format(v_null_stmts[v_i], 'dizhi_rust') INTO v_r;
        EXECUTE format(v_null_stmts[v_i], 'dp_std')     INTO v_s;
        EXECUTE format(v_null_stmts[v_i], 'dp_tle')     INTO v_t;
        IF v_r IS NULL AND v_s IS NULL AND v_t IS NULL THEN
            v_ok := v_ok + 1;
        ELSE
            v_bad := v_bad + 1;
            INSERT INTO oracle_failures(category, fn_name, case_desc, rust_val, std_val, tle_val)
            VALUES ('strict_null', 'fn_' || v_i, v_null_stmts[v_i], coalesce(v_r, 'NULL'), coalesce(v_s, 'NULL'), coalesce(v_t, 'NULL'));
        END IF;
    END LOOP;
    INSERT INTO oracle_summary VALUES ('strict_null', 'all_16_functions', v_tot, v_ok, v_bad, NULL);
END $nul$;

-- =========================================================================
-- 4. GENERATED ALWAYS AS (...) STORED & Expression Index Test
-- =========================================================================
\echo === 4. GENERATED STORED Column & Expression Index Test ===
CREATE TEMP TABLE invoices_portable_test (
    id serial PRIMARY KEY,
    gross_amt numeric NOT NULL,
    tax_rounded bigint GENERATED ALWAYS AS (dp_std.dizhi_round_tw_tax(gross_amt * 0.05 / 1.05)) STORED,
    vat_tax_tle text GENERATED ALWAYS AS ((dp_tle.dizhi_tw_vat_split(gross_amt))->>'tax') STORED,
    upper_tw text GENERATED ALWAYS AS (dp_std.dizhi_tw_amount_upper(dp_std.dizhi_round_tw_tax(gross_amt))) STORED
);

CREATE INDEX idx_invoices_upper_std ON invoices_portable_test (dp_std.dizhi_tw_amount_upper(dp_std.dizhi_round_tw_tax(gross_amt)));
CREATE INDEX idx_invoices_pmt_tle   ON invoices_portable_test (dp_tle.dizhi_pmt(gross_amt, 0.06, 12, 0));

INSERT INTO invoices_portable_test (gross_amt) VALUES (1050), (10500), (123456), (9999999);

SELECT id, gross_amt, tax_rounded, vat_tax_tle, upper_tw
FROM invoices_portable_test
ORDER BY id;

DO $$
DECLARE
    v_ok integer;
BEGIN
    SELECT count(*) INTO v_ok
    FROM invoices_portable_test
    WHERE vat_tax_tle::bigint = ((dizhi_rust.dizhi_tw_vat_split(gross_amt))->>'tax')::bigint
      AND upper_tw = dizhi_rust.dizhi_tw_amount_upper(dizhi_rust.dizhi_round_tw_tax(gross_amt));
    INSERT INTO oracle_summary VALUES ('pg_features', 'generated_stored_and_expr_idx', 4, v_ok, 4 - v_ok, NULL);
    IF v_ok <> 4 THEN
        INSERT INTO oracle_failures(category, fn_name, case_desc, rust_val, std_val, tle_val)
        VALUES ('pg_features', 'generated_stored_and_expr_idx', 'row mismatch', '4', v_ok::text, v_ok::text);
    END IF;
END $$;

-- =========================================================================
-- 5. Summary Report
-- =========================================================================
\echo === 5. 3-Way Oracle Summary ===
SELECT category, fn_name, total_vectors, exact_matches, mismatches
FROM oracle_summary
ORDER BY category, fn_name;

SELECT
    sum(total_vectors) AS total_vectors,
    sum(exact_matches) AS exact_matches,
    sum(mismatches) AS total_mismatches,
    sum(total_vectors) * 3 AS total_3way_evals
FROM oracle_summary;

\echo === Failures (should be 0 rows) ===
SELECT * FROM oracle_failures ORDER BY id LIMIT 20;

ROLLBACK;
