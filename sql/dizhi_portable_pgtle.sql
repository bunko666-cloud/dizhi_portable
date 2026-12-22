-- dizhi_portable 0.2.0 pg_tle installer
-- Registers dizhi_portable as a Trusted Language Extension (requires pg_tle and pgtle_admin role).
-- Usage:
--   psql -X -d YOURDB -f sql/dizhi_portable_pgtle.sql
--   CREATE EXTENSION dizhi_portable;
\set ON_ERROR_STOP on
SELECT pgtle.install_extension(
    'dizhi_portable',
    '0.2.0',
    'dizhi_portable (帝雉可攜版): pure SQL/PL/pgSQL portable edition of dizhi (commercial allocation, Taiwan VAT, progressive tiered fees, amortization, NPV/CAGR, Taiwan uppercase currency, reconciliation & day proration)',
$_dizhi_portable_$
-- dizhi_portable 0.2.0: pure SQL/PL/pgSQL portable edition of dizhi 0.2.0 (帝雉)
-- Same 16 function names, signatures, defaults, IMMUTABLE/PARALLEL SAFE/STRICT attributes,
-- rounding semantics, JSONB keys, and SQLSTATE 22023 errors as Rust/pgrx dizhi 0.2.0.
-- Compatible with PostgreSQL 14-19; zero external extensions required.
-- Works as standalone SQL, CREATE EXTENSION, or pg_tle.

-- =========================================================================
-- Group A: Exact Commercial Allocation & Rounding (4)
-- =========================================================================

CREATE FUNCTION dizhi_allocate_exact(
    total numeric,
    weights numeric[],
    scale integer DEFAULT 0
) RETURNS numeric[]
LANGUAGE plpgsql
IMMUTABLE STRICT PARALLEL SAFE
SET search_path = pg_catalog, pg_temp
AS $fn$
DECLARE
    v_w numeric;
    v_total_w numeric := 0;
    v_rounded_total numeric;
    v_is_neg boolean;
    v_pow10 numeric;
    v_unit numeric;
    v_total_units numeric;
    v_out numeric[];
BEGIN
    IF total = 'NaN'::numeric OR total = 'Infinity'::numeric OR total = '-Infinity'::numeric THEN
        RAISE EXCEPTION 'dizhi: non-finite numeric value is not allowed' USING ERRCODE = '22023';
    END IF;
    IF scale < 0 OR scale > 6 THEN
        RAISE EXCEPTION 'dizhi: scale must be between 0 and 6, got %', scale USING ERRCODE = '22023';
    END IF;
    IF pg_catalog.cardinality(weights) = 0 THEN
        RAISE EXCEPTION 'dizhi: weights array must not be empty' USING ERRCODE = '22023';
    END IF;

    FOREACH v_w IN ARRAY weights LOOP
        IF v_w IS NULL THEN
            RAISE EXCEPTION 'dizhi: weights array must not contain NULL elements' USING ERRCODE = '22023';
        END IF;
        IF v_w = 'NaN'::numeric OR v_w = 'Infinity'::numeric OR v_w = '-Infinity'::numeric THEN
            RAISE EXCEPTION 'dizhi: non-finite numeric value is not allowed' USING ERRCODE = '22023';
        END IF;
        IF v_w < 0 THEN
            RAISE EXCEPTION 'dizhi: weights must not contain negative values' USING ERRCODE = '22023';
        END IF;
        v_total_w := v_total_w + v_w;
    END LOOP;

    IF v_total_w = 0 THEN
        RAISE EXCEPTION 'dizhi: sum of weights must be greater than zero' USING ERRCODE = '22023';
    END IF;

    v_rounded_total := pg_catalog.round(total, scale);
    v_is_neg := (v_rounded_total < 0);
    v_pow10 := ('1' || pg_catalog.repeat('0', scale))::numeric;
    v_unit := CASE WHEN scale = 0 THEN 1::numeric ELSE ('0.' || pg_catalog.repeat('0', scale - 1) || '1')::numeric END;
    v_total_units := pg_catalog.abs(v_rounded_total) * v_pow10;

    WITH base AS (
        SELECT
            u.idx,
            pg_catalog.div(v_total_units * u.w, v_total_w) AS q,
            (v_total_units * u.w) - pg_catalog.div(v_total_units * u.w, v_total_w) * v_total_w AS r
        FROM pg_catalog.unnest(weights) WITH ORDINALITY AS u(w, idx)
    ),
    rem_info AS (
        SELECT (v_total_units - pg_catalog.sum(q))::bigint AS leftover FROM base
    ),
    ranked AS (
        SELECT
            b.idx,
            b.q,
            row_number() OVER (ORDER BY b.r DESC, b.idx ASC) AS rn
        FROM base b
    ),
    final_q AS (
        SELECT
            r.idx,
            CASE WHEN r.rn <= ri.leftover THEN r.q + 1 ELSE r.q END AS q_adj
        FROM ranked r
        CROSS JOIN rem_info ri
    )
    SELECT pg_catalog.array_agg(
        (CASE WHEN v_is_neg AND fq.q_adj <> 0 THEN -fq.q_adj ELSE fq.q_adj END) * v_unit
        ORDER BY fq.idx
    )
    INTO v_out
    FROM final_q fq;

    RETURN v_out;
END;
$fn$;

CREATE FUNCTION dizhi_allocate_equal(
    total numeric,
    parts integer,
    scale integer DEFAULT 0
) RETURNS numeric[]
LANGUAGE plpgsql
IMMUTABLE STRICT PARALLEL SAFE
SET search_path = pg_catalog, pg_temp
AS $fn$
DECLARE
    v_rounded_total numeric;
    v_is_neg boolean;
    v_pow10 numeric;
    v_unit numeric;
    v_total_units numeric;
    v_base numeric;
    v_rem integer;
    v_out numeric[];
    v_i integer;
    v_mag numeric;
BEGIN
    IF total = 'NaN'::numeric OR total = 'Infinity'::numeric OR total = '-Infinity'::numeric THEN
        RAISE EXCEPTION 'dizhi: non-finite numeric value is not allowed' USING ERRCODE = '22023';
    END IF;
    IF parts < 1 THEN
        RAISE EXCEPTION 'dizhi: parts must be >= 1, got %', parts USING ERRCODE = '22023';
    END IF;
    IF scale < 0 OR scale > 6 THEN
        RAISE EXCEPTION 'dizhi: scale must be between 0 and 6, got %', scale USING ERRCODE = '22023';
    END IF;

    v_rounded_total := pg_catalog.round(total, scale);
    v_is_neg := (v_rounded_total < 0);
    v_pow10 := ('1' || pg_catalog.repeat('0', scale))::numeric;
    v_unit := CASE WHEN scale = 0 THEN 1::numeric ELSE ('0.' || pg_catalog.repeat('0', scale - 1) || '1')::numeric END;
    v_total_units := pg_catalog.abs(v_rounded_total) * v_pow10;

    v_base := pg_catalog.div(v_total_units, parts::numeric);
    v_rem := (v_total_units - v_base * parts::numeric)::integer;

    v_out := ARRAY[]::numeric[];
    FOR v_i IN 1..parts LOOP
        v_mag := CASE WHEN v_i <= v_rem THEN v_base + 1 ELSE v_base END;
        v_out := pg_catalog.array_append(
            v_out,
            (CASE WHEN v_is_neg AND v_mag <> 0 THEN -v_mag ELSE v_mag END) * v_unit
        );
    END LOOP;

    RETURN v_out;
END;
$fn$;

CREATE FUNCTION dizhi_round_half_even(
    val numeric,
    scale integer DEFAULT 0
) RETURNS numeric
LANGUAGE plpgsql
IMMUTABLE STRICT PARALLEL SAFE
SET search_path = pg_catalog, pg_temp
AS $fn$
DECLARE
    v_is_neg boolean;
    v_u numeric;
    v_pow10 numeric;
    v_unit numeric;
    v_scaled numeric;
    v_q numeric;
    v_r numeric;
    v_twice_r numeric;
    v_res numeric;
BEGIN
    IF val = 'NaN'::numeric OR val = 'Infinity'::numeric OR val = '-Infinity'::numeric THEN
        RAISE EXCEPTION 'dizhi: non-finite numeric value is not allowed' USING ERRCODE = '22023';
    END IF;
    IF scale < -6 OR scale > 12 THEN
        RAISE EXCEPTION 'dizhi: scale must be between -6 and 12, got %', scale USING ERRCODE = '22023';
    END IF;

    IF val = 0 THEN
        RETURN pg_catalog.round(0::numeric, CASE WHEN scale > 0 THEN scale ELSE 0 END);
    END IF;

    v_is_neg := (val < 0);
    v_u := pg_catalog.abs(val);

    IF scale >= 0 THEN
        v_pow10 := ('1' || pg_catalog.repeat('0', scale))::numeric;
        v_unit := CASE WHEN scale = 0 THEN 1::numeric ELSE ('0.' || pg_catalog.repeat('0', scale - 1) || '1')::numeric END;
        v_scaled := v_u * v_pow10;
        v_q := pg_catalog.trunc(v_scaled);
        v_r := v_scaled - v_q;
        IF v_r > 0.5 OR (v_r = 0.5 AND pg_catalog.mod(v_q, 2::numeric) = 1) THEN
            v_q := v_q + 1;
        END IF;
        RETURN (CASE WHEN v_is_neg AND v_q <> 0 THEN -v_q ELSE v_q END) * v_unit;
    ELSE
        v_pow10 := ('1' || pg_catalog.repeat('0', -scale))::numeric;
        v_q := pg_catalog.div(v_u, v_pow10);
        v_r := v_u - v_q * v_pow10;
        v_twice_r := v_r * 2;
        IF v_twice_r > v_pow10 OR (v_twice_r = v_pow10 AND pg_catalog.mod(v_q, 2::numeric) = 1) THEN
            v_q := v_q + 1;
        END IF;
        v_res := v_q * v_pow10;
        IF v_is_neg AND v_res <> 0 THEN
            v_res := -v_res;
        END IF;
        RETURN v_res;
    END IF;
END;
$fn$;

CREATE FUNCTION dizhi_round_tw_tax(
    val numeric
) RETURNS bigint
LANGUAGE plpgsql
IMMUTABLE STRICT PARALLEL SAFE
SET search_path = pg_catalog, pg_temp
AS $fn$
DECLARE
    v_r numeric;
BEGIN
    IF val = 'NaN'::numeric OR val = 'Infinity'::numeric OR val = '-Infinity'::numeric THEN
        RAISE EXCEPTION 'dizhi: non-finite numeric value is not allowed' USING ERRCODE = '22023';
    END IF;
    v_r := pg_catalog.round(val, 0);
    IF v_r < -9223372036854775808::numeric OR v_r > 9223372036854775807::numeric THEN
        RAISE EXCEPTION 'dizhi: integer overflow (exceeds bigint range)' USING ERRCODE = '22023';
    END IF;
    RETURN v_r::bigint;
END;
$fn$;

-- =========================================================================
-- Group B: Taiwan VAT & Tiered Progressive Fees (4)
-- =========================================================================

CREATE FUNCTION dizhi_tw_vat_split(
    gross_amount numeric,
    tax_rate numeric DEFAULT 0.05
) RETURNS jsonb
LANGUAGE plpgsql
IMMUTABLE STRICT PARALLEL SAFE
SET search_path = pg_catalog, pg_temp
AS $fn$
DECLARE
    v_gross_num numeric;
    v_gross bigint;
    v_denom numeric;
    v_ua numeric;
    v_q numeric;
    v_r numeric;
    v_net_num numeric;
    v_net bigint;
    v_tax_num numeric;
    v_tax bigint;
BEGIN
    IF gross_amount = 'NaN'::numeric OR gross_amount = 'Infinity'::numeric OR gross_amount = '-Infinity'::numeric
       OR tax_rate = 'NaN'::numeric OR tax_rate = 'Infinity'::numeric OR tax_rate = '-Infinity'::numeric THEN
        RAISE EXCEPTION 'dizhi: non-finite numeric value is not allowed' USING ERRCODE = '22023';
    END IF;
    IF tax_rate < 0 THEN
        RAISE EXCEPTION 'dizhi: tax_rate must be >= 0' USING ERRCODE = '22023';
    END IF;

    v_gross_num := pg_catalog.round(gross_amount, 0);
    IF v_gross_num < -9223372036854775808::numeric OR v_gross_num > 9223372036854775807::numeric THEN
        RAISE EXCEPTION 'dizhi: integer overflow (exceeds bigint range)' USING ERRCODE = '22023';
    END IF;
    v_gross := v_gross_num::bigint;

    v_denom := 1::numeric + tax_rate;
    v_ua := pg_catalog.abs(v_gross::numeric);
    IF v_ua = 0 THEN
        v_net_num := 0;
    ELSE
        v_q := pg_catalog.div(v_ua, v_denom);
        v_r := v_ua - v_q * v_denom;
        IF v_r * 2 >= v_denom THEN
            v_q := v_q + 1;
        END IF;
        v_net_num := CASE WHEN v_gross < 0 AND v_q <> 0 THEN -v_q ELSE v_q END;
    END IF;

    IF v_net_num < -9223372036854775808::numeric OR v_net_num > 9223372036854775807::numeric THEN
        RAISE EXCEPTION 'dizhi: integer overflow (exceeds bigint range)' USING ERRCODE = '22023';
    END IF;
    v_net := v_net_num::bigint;

    v_tax_num := v_gross::numeric - v_net::numeric;
    IF v_tax_num < -9223372036854775808::numeric OR v_tax_num > 9223372036854775807::numeric THEN
        RAISE EXCEPTION 'dizhi: integer overflow computing tax' USING ERRCODE = '22023';
    END IF;
    v_tax := v_tax_num::bigint;

    RETURN pg_catalog.jsonb_build_object(
        'gross', v_gross,
        'net', v_net,
        'tax', v_tax,
        'rate', pg_catalog.trim_scale(tax_rate)
    );
END;
$fn$;

CREATE FUNCTION dizhi_tw_vat_add(
    net_amount numeric,
    tax_rate numeric DEFAULT 0.05
) RETURNS jsonb
LANGUAGE plpgsql
IMMUTABLE STRICT PARALLEL SAFE
SET search_path = pg_catalog, pg_temp
AS $fn$
DECLARE
    v_net_num numeric;
    v_net bigint;
    v_tax_num numeric;
    v_tax bigint;
    v_gross_num numeric;
    v_gross bigint;
BEGIN
    IF net_amount = 'NaN'::numeric OR net_amount = 'Infinity'::numeric OR net_amount = '-Infinity'::numeric
       OR tax_rate = 'NaN'::numeric OR tax_rate = 'Infinity'::numeric OR tax_rate = '-Infinity'::numeric THEN
        RAISE EXCEPTION 'dizhi: non-finite numeric value is not allowed' USING ERRCODE = '22023';
    END IF;
    IF tax_rate < 0 THEN
        RAISE EXCEPTION 'dizhi: tax_rate must be >= 0' USING ERRCODE = '22023';
    END IF;

    v_net_num := pg_catalog.round(net_amount, 0);
    IF v_net_num < -9223372036854775808::numeric OR v_net_num > 9223372036854775807::numeric THEN
        RAISE EXCEPTION 'dizhi: integer overflow (exceeds bigint range)' USING ERRCODE = '22023';
    END IF;
    v_net := v_net_num::bigint;

    v_tax_num := pg_catalog.round(v_net::numeric * tax_rate, 0);
    IF v_tax_num < -9223372036854775808::numeric OR v_tax_num > 9223372036854775807::numeric THEN
        RAISE EXCEPTION 'dizhi: integer overflow (exceeds bigint range)' USING ERRCODE = '22023';
    END IF;
    v_tax := v_tax_num::bigint;

    v_gross_num := v_net::numeric + v_tax::numeric;
    IF v_gross_num < -9223372036854775808::numeric OR v_gross_num > 9223372036854775807::numeric THEN
        RAISE EXCEPTION 'dizhi: integer overflow computing gross' USING ERRCODE = '22023';
    END IF;
    v_gross := v_gross_num::bigint;

    RETURN pg_catalog.jsonb_build_object(
        'gross', v_gross,
        'net', v_net,
        'tax', v_tax,
        'rate', pg_catalog.trim_scale(tax_rate)
    );
END;
$fn$;

CREATE FUNCTION dizhi_tiered_fee(
    amount numeric,
    brackets numeric[],
    rates numeric[]
) RETURNS numeric
LANGUAGE plpgsql
IMMUTABLE STRICT PARALLEL SAFE
SET search_path = pg_catalog, pg_temp
AS $fn$
DECLARE
    v_nb integer;
    v_nr integer;
    v_b numeric[];
    v_r numeric[];
    v_i integer;
    v_fee numeric := 0;
    v_prev numeric := 0;
    v_upper numeric;
BEGIN
    IF amount = 'NaN'::numeric OR amount = 'Infinity'::numeric OR amount = '-Infinity'::numeric THEN
        RAISE EXCEPTION 'dizhi: non-finite numeric value is not allowed' USING ERRCODE = '22023';
    END IF;
    IF amount < 0 THEN
        RAISE EXCEPTION 'dizhi: amount must be >= 0' USING ERRCODE = '22023';
    END IF;

    v_nb := pg_catalog.cardinality(brackets);
    v_nr := pg_catalog.cardinality(rates);
    IF v_nb = 0 THEN
        RAISE EXCEPTION 'dizhi: brackets array must not be empty' USING ERRCODE = '22023';
    END IF;
    IF v_nr <> v_nb AND v_nr <> v_nb + 1 THEN
        RAISE EXCEPTION 'dizhi: rates length (%) must equal brackets length (%) or brackets length + 1', v_nr, v_nb USING ERRCODE = '22023';
    END IF;

    SELECT pg_catalog.array_agg(u.val ORDER BY u.idx) INTO v_b
    FROM pg_catalog.unnest(brackets) WITH ORDINALITY AS u(val, idx);
    SELECT pg_catalog.array_agg(u.val ORDER BY u.idx) INTO v_r
    FROM pg_catalog.unnest(rates) WITH ORDINALITY AS u(val, idx);

    FOR v_i IN 1..v_nb LOOP
        IF v_b[v_i] IS NULL THEN
            RAISE EXCEPTION 'dizhi: brackets array must not contain NULL elements' USING ERRCODE = '22023';
        END IF;
        IF v_b[v_i] = 'NaN'::numeric OR v_b[v_i] = 'Infinity'::numeric OR v_b[v_i] = '-Infinity'::numeric THEN
            RAISE EXCEPTION 'dizhi: non-finite numeric value is not allowed' USING ERRCODE = '22023';
        END IF;
        IF v_b[v_i] <= 0 THEN
            RAISE EXCEPTION 'dizhi: brackets must all be > 0' USING ERRCODE = '22023';
        END IF;
        IF v_i > 1 AND v_b[v_i] <= v_b[v_i - 1] THEN
            RAISE EXCEPTION 'dizhi: brackets must be strictly ascending' USING ERRCODE = '22023';
        END IF;
    END LOOP;

    FOR v_i IN 1..v_nr LOOP
        IF v_r[v_i] IS NULL THEN
            RAISE EXCEPTION 'dizhi: rates array must not contain NULL elements' USING ERRCODE = '22023';
        END IF;
        IF v_r[v_i] = 'NaN'::numeric OR v_r[v_i] = 'Infinity'::numeric OR v_r[v_i] = '-Infinity'::numeric THEN
            RAISE EXCEPTION 'dizhi: non-finite numeric value is not allowed' USING ERRCODE = '22023';
        END IF;
        IF v_r[v_i] < 0 THEN
            RAISE EXCEPTION 'dizhi: rates must not contain negative values' USING ERRCODE = '22023';
        END IF;
    END LOOP;

    FOR v_i IN 1..v_nb LOOP
        IF amount <= v_prev THEN
            EXIT;
        END IF;
        v_upper := CASE WHEN amount < v_b[v_i] THEN amount ELSE v_b[v_i] END;
        v_fee := v_fee + (v_upper - v_prev) * v_r[v_i];
        v_prev := v_b[v_i];
    END LOOP;

    IF v_nr = v_nb + 1 AND amount > v_prev THEN
        v_fee := v_fee + (amount - v_prev) * v_r[v_nb + 1];
    END IF;

    RETURN pg_catalog.round(v_fee, 6);
END;
$fn$;

CREATE FUNCTION dizhi_effective_rate(
    amount numeric,
    brackets numeric[],
    rates numeric[]
) RETURNS numeric
LANGUAGE plpgsql
IMMUTABLE STRICT PARALLEL SAFE
SET search_path = pg_catalog, pg_temp
AS $fn$
DECLARE
    v_nb integer;
    v_nr integer;
    v_b numeric[];
    v_r numeric[];
    v_i integer;
    v_fee numeric := 0;
    v_prev numeric := 0;
    v_upper numeric;
    v_scaled numeric;
    v_q numeric;
    v_rem numeric;
BEGIN
    IF amount = 'NaN'::numeric OR amount = 'Infinity'::numeric OR amount = '-Infinity'::numeric THEN
        RAISE EXCEPTION 'dizhi: non-finite numeric value is not allowed' USING ERRCODE = '22023';
    END IF;
    IF amount < 0 THEN
        RAISE EXCEPTION 'dizhi: amount must be >= 0' USING ERRCODE = '22023';
    END IF;

    v_nb := pg_catalog.cardinality(brackets);
    v_nr := pg_catalog.cardinality(rates);
    IF v_nb = 0 THEN
        RAISE EXCEPTION 'dizhi: brackets array must not be empty' USING ERRCODE = '22023';
    END IF;
    IF v_nr <> v_nb AND v_nr <> v_nb + 1 THEN
        RAISE EXCEPTION 'dizhi: rates length (%) must equal brackets length (%) or brackets length + 1', v_nr, v_nb USING ERRCODE = '22023';
    END IF;

    SELECT pg_catalog.array_agg(u.val ORDER BY u.idx) INTO v_b
    FROM pg_catalog.unnest(brackets) WITH ORDINALITY AS u(val, idx);
    SELECT pg_catalog.array_agg(u.val ORDER BY u.idx) INTO v_r
    FROM pg_catalog.unnest(rates) WITH ORDINALITY AS u(val, idx);

    FOR v_i IN 1..v_nb LOOP
        IF v_b[v_i] IS NULL THEN
            RAISE EXCEPTION 'dizhi: brackets array must not contain NULL elements' USING ERRCODE = '22023';
        END IF;
        IF v_b[v_i] = 'NaN'::numeric OR v_b[v_i] = 'Infinity'::numeric OR v_b[v_i] = '-Infinity'::numeric THEN
            RAISE EXCEPTION 'dizhi: non-finite numeric value is not allowed' USING ERRCODE = '22023';
        END IF;
        IF v_b[v_i] <= 0 THEN
            RAISE EXCEPTION 'dizhi: brackets must all be > 0' USING ERRCODE = '22023';
        END IF;
        IF v_i > 1 AND v_b[v_i] <= v_b[v_i - 1] THEN
            RAISE EXCEPTION 'dizhi: brackets must be strictly ascending' USING ERRCODE = '22023';
        END IF;
    END LOOP;

    FOR v_i IN 1..v_nr LOOP
        IF v_r[v_i] IS NULL THEN
            RAISE EXCEPTION 'dizhi: rates array must not contain NULL elements' USING ERRCODE = '22023';
        END IF;
        IF v_r[v_i] = 'NaN'::numeric OR v_r[v_i] = 'Infinity'::numeric OR v_r[v_i] = '-Infinity'::numeric THEN
            RAISE EXCEPTION 'dizhi: non-finite numeric value is not allowed' USING ERRCODE = '22023';
        END IF;
        IF v_r[v_i] < 0 THEN
            RAISE EXCEPTION 'dizhi: rates must not contain negative values' USING ERRCODE = '22023';
        END IF;
    END LOOP;

    FOR v_i IN 1..v_nb LOOP
        IF amount <= v_prev THEN
            EXIT;
        END IF;
        v_upper := CASE WHEN amount < v_b[v_i] THEN amount ELSE v_b[v_i] END;
        v_fee := v_fee + (v_upper - v_prev) * v_r[v_i];
        v_prev := v_b[v_i];
    END LOOP;

    IF v_nr = v_nb + 1 AND amount > v_prev THEN
        v_fee := v_fee + (amount - v_prev) * v_r[v_nb + 1];
    END IF;

    IF amount = 0 OR v_fee = 0 THEN
        RETURN 0.000000::numeric;
    END IF;

    v_scaled := v_fee * 1000000::numeric;
    v_q := pg_catalog.div(v_scaled, amount);
    v_rem := v_scaled - v_q * amount;
    IF v_rem * 2 >= amount THEN
        v_q := v_q + 1;
    END IF;
    RETURN v_q * 0.000001::numeric;
END;
$fn$;

-- =========================================================================
-- Group C: Installment Amortization, NPV & CAGR (5)
-- =========================================================================

CREATE FUNCTION dizhi_pmt(
    principal numeric,
    annual_rate numeric,
    periods integer,
    scale integer DEFAULT 0
) RETURNS numeric
LANGUAGE plpgsql
IMMUTABLE STRICT PARALLEL SAFE
SET search_path = pg_catalog, pg_temp
AS $fn$
DECLARE
    v_pow10 numeric;
    v_unit numeric;
    v_pow36 numeric := 1000000000000000000000000000000000000::numeric;
    v_unit36 numeric := 0.000000000000000000000000000000000001::numeric;
    v_r numeric;
    v_scaled numeric;
    v_q numeric;
    v_rem numeric;
    v_factor numeric := 1;
    v_base numeric;
    v_exp integer;
    v_num numeric;
    v_den numeric;
BEGIN
    IF principal = 'NaN'::numeric OR principal = 'Infinity'::numeric OR principal = '-Infinity'::numeric
       OR annual_rate = 'NaN'::numeric OR annual_rate = 'Infinity'::numeric OR annual_rate = '-Infinity'::numeric THEN
        RAISE EXCEPTION 'dizhi: non-finite numeric value is not allowed' USING ERRCODE = '22023';
    END IF;
    IF principal < 0 THEN
        RAISE EXCEPTION 'dizhi: principal must be >= 0' USING ERRCODE = '22023';
    END IF;
    IF annual_rate < 0 THEN
        RAISE EXCEPTION 'dizhi: annual_rate must be >= 0' USING ERRCODE = '22023';
    END IF;
    IF periods < 1 OR periods > 12000 THEN
        RAISE EXCEPTION 'dizhi: periods must be between 1 and 12000, got %', periods USING ERRCODE = '22023';
    END IF;
    IF scale < 0 OR scale > 6 THEN
        RAISE EXCEPTION 'dizhi: scale must be between 0 and 6, got %', scale USING ERRCODE = '22023';
    END IF;

    IF principal = 0 THEN
        RETURN pg_catalog.round(0::numeric, scale);
    END IF;

    v_pow10 := ('1' || pg_catalog.repeat('0', scale))::numeric;
    v_unit := CASE WHEN scale = 0 THEN 1::numeric ELSE ('0.' || pg_catalog.repeat('0', scale - 1) || '1')::numeric END;

    IF annual_rate = 0 THEN
        v_scaled := principal * v_pow10;
        v_q := pg_catalog.div(v_scaled, periods::numeric);
        v_rem := v_scaled - v_q * periods::numeric;
        IF v_rem * 2 >= periods::numeric THEN
            v_q := v_q + 1;
        END IF;
        RETURN v_q * v_unit;
    END IF;

    -- r = div_round_half_away(annual_rate, 12, 36)
    v_scaled := annual_rate * v_pow36;
    v_q := pg_catalog.div(v_scaled, 12::numeric);
    v_rem := v_scaled - v_q * 12::numeric;
    IF v_rem * 2 >= 12::numeric THEN
        v_q := v_q + 1;
    END IF;
    v_r := v_q * v_unit36;

    -- factor = pow_u32_prec(1 + r, periods, 36)
    v_base := pg_catalog.round(1::numeric + v_r, 36);
    v_exp := periods;
    WHILE v_exp > 0 LOOP
        IF (v_exp & 1) = 1 THEN
            v_factor := pg_catalog.round(v_factor * v_base, 36);
        END IF;
        v_exp := v_exp >> 1;
        IF v_exp > 0 THEN
            v_base := pg_catalog.round(v_base * v_base, 36);
        END IF;
    END LOOP;

    v_num := principal * v_r * v_factor;
    v_den := v_factor - 1::numeric;

    v_scaled := v_num * v_pow10;
    v_q := pg_catalog.div(v_scaled, v_den);
    v_rem := v_scaled - v_q * v_den;
    IF v_rem * 2 >= v_den THEN
        v_q := v_q + 1;
    END IF;
    RETURN v_q * v_unit;
END;
$fn$;

CREATE FUNCTION dizhi_amortize_summary(
    principal numeric,
    annual_rate numeric,
    periods integer,
    scale integer DEFAULT 0
) RETURNS jsonb
LANGUAGE plpgsql
IMMUTABLE STRICT PARALLEL SAFE
SET search_path = pg_catalog, pg_temp
AS $fn$
DECLARE
    v_pow10 numeric;
    v_unit numeric;
    v_pow36 numeric := 1000000000000000000000000000000000000::numeric;
    v_unit36 numeric := 0.000000000000000000000000000000000001::numeric;
    v_zero numeric;
    v_bal numeric;
    v_base_pmt numeric;
    v_r numeric;
    v_scaled numeric;
    v_q numeric;
    v_rem numeric;
    v_factor numeric := 1;
    v_base numeric;
    v_exp integer;
    v_num numeric;
    v_den numeric;
    v_total_payment numeric;
    v_total_interest numeric;
    v_last_payment numeric;
    v_k integer;
    v_interest numeric;
    v_prin numeric;
    v_pay numeric;
BEGIN
    IF principal = 'NaN'::numeric OR principal = 'Infinity'::numeric OR principal = '-Infinity'::numeric
       OR annual_rate = 'NaN'::numeric OR annual_rate = 'Infinity'::numeric OR annual_rate = '-Infinity'::numeric THEN
        RAISE EXCEPTION 'dizhi: non-finite numeric value is not allowed' USING ERRCODE = '22023';
    END IF;
    IF principal < 0 THEN
        RAISE EXCEPTION 'dizhi: principal must be >= 0' USING ERRCODE = '22023';
    END IF;
    IF annual_rate < 0 THEN
        RAISE EXCEPTION 'dizhi: annual_rate must be >= 0' USING ERRCODE = '22023';
    END IF;
    IF periods < 1 OR periods > 12000 THEN
        RAISE EXCEPTION 'dizhi: periods must be between 1 and 12000, got %', periods USING ERRCODE = '22023';
    END IF;
    IF scale < 0 OR scale > 6 THEN
        RAISE EXCEPTION 'dizhi: scale must be between 0 and 6, got %', scale USING ERRCODE = '22023';
    END IF;

    v_pow10 := ('1' || pg_catalog.repeat('0', scale))::numeric;
    v_unit := CASE WHEN scale = 0 THEN 1::numeric ELSE ('0.' || pg_catalog.repeat('0', scale - 1) || '1')::numeric END;
    v_zero := pg_catalog.round(0::numeric, scale);
    v_bal := pg_catalog.round(principal, scale);

    -- base_pmt = pmt(bal, annual_rate, periods, scale)
    IF v_bal = 0 THEN
        v_base_pmt := v_zero;
    ELSIF annual_rate = 0 THEN
        v_scaled := v_bal * v_pow10;
        v_q := pg_catalog.div(v_scaled, periods::numeric);
        v_rem := v_scaled - v_q * periods::numeric;
        IF v_rem * 2 >= periods::numeric THEN
            v_q := v_q + 1;
        END IF;
        v_base_pmt := v_q * v_unit;
    ELSE
        v_scaled := annual_rate * v_pow36;
        v_q := pg_catalog.div(v_scaled, 12::numeric);
        v_rem := v_scaled - v_q * 12::numeric;
        IF v_rem * 2 >= 12::numeric THEN
            v_q := v_q + 1;
        END IF;
        v_r := v_q * v_unit36;

        v_base := pg_catalog.round(1::numeric + v_r, 36);
        v_exp := periods;
        WHILE v_exp > 0 LOOP
            IF (v_exp & 1) = 1 THEN
                v_factor := pg_catalog.round(v_factor * v_base, 36);
            END IF;
            v_exp := v_exp >> 1;
            IF v_exp > 0 THEN
                v_base := pg_catalog.round(v_base * v_base, 36);
            END IF;
        END LOOP;

        v_num := v_bal * v_r * v_factor;
        v_den := v_factor - 1::numeric;
        v_scaled := v_num * v_pow10;
        v_q := pg_catalog.div(v_scaled, v_den);
        v_rem := v_scaled - v_q * v_den;
        IF v_rem * 2 >= v_den THEN
            v_q := v_q + 1;
        END IF;
        v_base_pmt := v_q * v_unit;
    END IF;

    v_total_payment := v_zero;
    v_total_interest := v_zero;
    v_last_payment := v_zero;

    FOR v_k IN 1..periods LOOP
        IF annual_rate = 0 OR v_bal = 0 THEN
            v_interest := v_zero;
        ELSE
            v_scaled := (v_bal * annual_rate) * v_pow10;
            v_q := pg_catalog.div(v_scaled, 12::numeric);
            v_rem := v_scaled - v_q * 12::numeric;
            IF v_rem * 2 >= 12::numeric THEN
                v_q := v_q + 1;
            END IF;
            v_interest := v_q * v_unit;
        END IF;

        IF v_k < periods THEN
            v_prin := v_base_pmt - v_interest;
            IF v_prin < 0 THEN
                v_prin := v_zero;
            END IF;
            IF v_prin > v_bal THEN
                v_prin := v_bal;
            END IF;
            v_pay := pg_catalog.round(v_prin + v_interest, scale);
            v_prin := pg_catalog.round(v_prin, scale);
        ELSE
            v_prin := v_bal;
            v_pay := pg_catalog.round(v_prin + v_interest, scale);
        END IF;

        v_bal := pg_catalog.round(v_bal - v_prin, scale);
        v_total_payment := pg_catalog.round(v_total_payment + v_pay, scale);
        v_total_interest := pg_catalog.round(v_total_interest + v_interest, scale);
        v_last_payment := v_pay;
    END LOOP;

    RETURN pg_catalog.jsonb_build_object(
        'pmt', v_base_pmt,
        'total_payment', v_total_payment,
        'total_interest', v_total_interest,
        'last_payment', v_last_payment,
        'periods', periods
    );
END;
$fn$;

CREATE FUNCTION dizhi_amortize_period(
    principal numeric,
    annual_rate numeric,
    periods integer,
    target_period integer,
    scale integer DEFAULT 0
) RETURNS jsonb
LANGUAGE plpgsql
IMMUTABLE STRICT PARALLEL SAFE
SET search_path = pg_catalog, pg_temp
AS $fn$
DECLARE
    v_pow10 numeric;
    v_unit numeric;
    v_pow36 numeric := 1000000000000000000000000000000000000::numeric;
    v_unit36 numeric := 0.000000000000000000000000000000000001::numeric;
    v_zero numeric;
    v_bal numeric;
    v_begin_bal numeric;
    v_base_pmt numeric;
    v_r numeric;
    v_scaled numeric;
    v_q numeric;
    v_rem numeric;
    v_factor numeric := 1;
    v_base numeric;
    v_exp integer;
    v_num numeric;
    v_den numeric;
    v_k integer;
    v_interest numeric;
    v_prin numeric;
    v_pay numeric;
BEGIN
    IF principal = 'NaN'::numeric OR principal = 'Infinity'::numeric OR principal = '-Infinity'::numeric
       OR annual_rate = 'NaN'::numeric OR annual_rate = 'Infinity'::numeric OR annual_rate = '-Infinity'::numeric THEN
        RAISE EXCEPTION 'dizhi: non-finite numeric value is not allowed' USING ERRCODE = '22023';
    END IF;
    IF principal < 0 THEN
        RAISE EXCEPTION 'dizhi: principal must be >= 0' USING ERRCODE = '22023';
    END IF;
    IF annual_rate < 0 THEN
        RAISE EXCEPTION 'dizhi: annual_rate must be >= 0' USING ERRCODE = '22023';
    END IF;
    IF periods < 1 OR periods > 12000 THEN
        RAISE EXCEPTION 'dizhi: periods must be between 1 and 12000, got %', periods USING ERRCODE = '22023';
    END IF;
    IF scale < 0 OR scale > 6 THEN
        RAISE EXCEPTION 'dizhi: scale must be between 0 and 6, got %', scale USING ERRCODE = '22023';
    END IF;
    IF target_period < 1 OR target_period > periods THEN
        RAISE EXCEPTION 'dizhi: target_period must be between 1 and %, got %', periods, target_period USING ERRCODE = '22023';
    END IF;

    v_pow10 := ('1' || pg_catalog.repeat('0', scale))::numeric;
    v_unit := CASE WHEN scale = 0 THEN 1::numeric ELSE ('0.' || pg_catalog.repeat('0', scale - 1) || '1')::numeric END;
    v_zero := pg_catalog.round(0::numeric, scale);
    v_bal := pg_catalog.round(principal, scale);

    IF v_bal = 0 THEN
        v_base_pmt := v_zero;
    ELSIF annual_rate = 0 THEN
        v_scaled := v_bal * v_pow10;
        v_q := pg_catalog.div(v_scaled, periods::numeric);
        v_rem := v_scaled - v_q * periods::numeric;
        IF v_rem * 2 >= periods::numeric THEN
            v_q := v_q + 1;
        END IF;
        v_base_pmt := v_q * v_unit;
    ELSE
        v_scaled := annual_rate * v_pow36;
        v_q := pg_catalog.div(v_scaled, 12::numeric);
        v_rem := v_scaled - v_q * 12::numeric;
        IF v_rem * 2 >= 12::numeric THEN
            v_q := v_q + 1;
        END IF;
        v_r := v_q * v_unit36;

        v_base := pg_catalog.round(1::numeric + v_r, 36);
        v_exp := periods;
        WHILE v_exp > 0 LOOP
            IF (v_exp & 1) = 1 THEN
                v_factor := pg_catalog.round(v_factor * v_base, 36);
            END IF;
            v_exp := v_exp >> 1;
            IF v_exp > 0 THEN
                v_base := pg_catalog.round(v_base * v_base, 36);
            END IF;
        END LOOP;

        v_num := v_bal * v_r * v_factor;
        v_den := v_factor - 1::numeric;
        v_scaled := v_num * v_pow10;
        v_q := pg_catalog.div(v_scaled, v_den);
        v_rem := v_scaled - v_q * v_den;
        IF v_rem * 2 >= v_den THEN
            v_q := v_q + 1;
        END IF;
        v_base_pmt := v_q * v_unit;
    END IF;

    FOR v_k IN 1..target_period LOOP
        v_begin_bal := v_bal;
        IF annual_rate = 0 OR v_bal = 0 THEN
            v_interest := v_zero;
        ELSE
            v_scaled := (v_bal * annual_rate) * v_pow10;
            v_q := pg_catalog.div(v_scaled, 12::numeric);
            v_rem := v_scaled - v_q * 12::numeric;
            IF v_rem * 2 >= 12::numeric THEN
                v_q := v_q + 1;
            END IF;
            v_interest := v_q * v_unit;
        END IF;

        IF v_k < periods THEN
            v_prin := v_base_pmt - v_interest;
            IF v_prin < 0 THEN
                v_prin := v_zero;
            END IF;
            IF v_prin > v_bal THEN
                v_prin := v_bal;
            END IF;
            v_pay := pg_catalog.round(v_prin + v_interest, scale);
            v_prin := pg_catalog.round(v_prin, scale);
        ELSE
            v_prin := v_bal;
            v_pay := pg_catalog.round(v_prin + v_interest, scale);
        END IF;

        v_bal := pg_catalog.round(v_bal - v_prin, scale);
    END LOOP;

    RETURN pg_catalog.jsonb_build_object(
        'period', target_period,
        'begin_balance', v_begin_bal,
        'payment', v_pay,
        'principal', v_prin,
        'interest', v_interest,
        'end_balance', v_bal
    );
END;
$fn$;

CREATE FUNCTION dizhi_npv(
    rate numeric,
    cashflows numeric[]
) RETURNS numeric
LANGUAGE plpgsql
IMMUTABLE STRICT PARALLEL SAFE
SET search_path = pg_catalog, pg_temp
AS $fn$
DECLARE
    v_pow36 numeric := 1000000000000000000000000000000000000::numeric;
    v_unit36 numeric := 0.000000000000000000000000000000000001::numeric;
    v_one_plus_r numeric;
    v_sum numeric := 0;
    v_denom numeric := 1;
    v_cf numeric;
    v_t integer := 0;
    v_ua numeric;
    v_scaled numeric;
    v_q numeric;
    v_rem numeric;
    v_pv numeric;
BEGIN
    IF rate = 'NaN'::numeric OR rate = 'Infinity'::numeric OR rate = '-Infinity'::numeric THEN
        RAISE EXCEPTION 'dizhi: non-finite numeric value is not allowed' USING ERRCODE = '22023';
    END IF;
    IF rate <= -1 THEN
        RAISE EXCEPTION 'dizhi: rate must be > -1' USING ERRCODE = '22023';
    END IF;
    IF pg_catalog.cardinality(cashflows) = 0 THEN
        RAISE EXCEPTION 'dizhi: cashflows array must not be empty' USING ERRCODE = '22023';
    END IF;

    FOREACH v_cf IN ARRAY cashflows LOOP
        IF v_cf IS NULL THEN
            RAISE EXCEPTION 'dizhi: cashflows array must not contain NULL elements' USING ERRCODE = '22023';
        END IF;
        IF v_cf = 'NaN'::numeric OR v_cf = 'Infinity'::numeric OR v_cf = '-Infinity'::numeric THEN
            RAISE EXCEPTION 'dizhi: non-finite numeric value is not allowed' USING ERRCODE = '22023';
        END IF;
    END LOOP;

    v_one_plus_r := 1::numeric + rate;
    FOREACH v_cf IN ARRAY cashflows LOOP
        IF v_t = 0 THEN
            v_sum := v_sum + v_cf;
        ELSE
            v_denom := pg_catalog.round(v_denom * v_one_plus_r, 36);
            IF v_cf = 0 THEN
                v_pv := 0;
            ELSE
                v_ua := pg_catalog.abs(v_cf);
                v_scaled := v_ua * v_pow36;
                v_q := pg_catalog.div(v_scaled, v_denom);
                v_rem := v_scaled - v_q * v_denom;
                IF v_rem * 2 >= v_denom THEN
                    v_q := v_q + 1;
                END IF;
                v_pv := (CASE WHEN v_cf < 0 AND v_q <> 0 THEN -v_q ELSE v_q END) * v_unit36;
            END IF;
            v_sum := v_sum + v_pv;
        END IF;
        v_t := v_t + 1;
    END LOOP;

    RETURN pg_catalog.round(v_sum, 6);
END;
$fn$;

CREATE FUNCTION dizhi_cagr(
    begin_val numeric,
    end_val numeric,
    years numeric
) RETURNS numeric
LANGUAGE plpgsql
IMMUTABLE STRICT PARALLEL SAFE
SET search_path = pg_catalog, pg_temp
AS $fn$
DECLARE
    v_pow18 numeric := 1000000000000000000::numeric;
    v_unit18 numeric := 0.000000000000000001::numeric;
    v_scaled numeric;
    v_q numeric;
    v_rem numeric;
    v_ratio_num numeric;
    v_ratio double precision;
    v_y double precision;
    v_val double precision;
BEGIN
    IF begin_val = 'NaN'::numeric OR begin_val = 'Infinity'::numeric OR begin_val = '-Infinity'::numeric
       OR end_val = 'NaN'::numeric OR end_val = 'Infinity'::numeric OR end_val = '-Infinity'::numeric
       OR years = 'NaN'::numeric OR years = 'Infinity'::numeric OR years = '-Infinity'::numeric THEN
        RAISE EXCEPTION 'dizhi: non-finite numeric value is not allowed' USING ERRCODE = '22023';
    END IF;
    IF begin_val <= 0 THEN
        RAISE EXCEPTION 'dizhi: begin_val must be > 0' USING ERRCODE = '22023';
    END IF;
    IF end_val <= 0 THEN
        RAISE EXCEPTION 'dizhi: end_val must be > 0' USING ERRCODE = '22023';
    END IF;
    IF years <= 0 THEN
        RAISE EXCEPTION 'dizhi: years must be > 0' USING ERRCODE = '22023';
    END IF;

    IF begin_val = end_val THEN
        RETURN 0.000000::numeric;
    END IF;

    v_scaled := end_val * v_pow18;
    v_q := pg_catalog.div(v_scaled, begin_val);
    v_rem := v_scaled - v_q * begin_val;
    IF v_rem * 2 >= begin_val THEN
        v_q := v_q + 1;
    END IF;
    v_ratio_num := v_q * v_unit18;

    BEGIN
        v_ratio := v_ratio_num::double precision;
        v_y := years::double precision;
        IF v_ratio = 'Infinity'::double precision OR v_ratio = '-Infinity'::double precision OR v_ratio = 'NaN'::double precision
           OR v_y = 'Infinity'::double precision OR v_y = '-Infinity'::double precision OR v_y = 'NaN'::double precision
           OR v_y = 0 THEN
            RAISE EXCEPTION 'dizhi: numeric value overflows floating point' USING ERRCODE = '22023';
        END IF;
        v_val := pg_catalog.power(v_ratio, 1.0::double precision / v_y) - 1.0::double precision;
        IF v_val = 'Infinity'::double precision OR v_val = '-Infinity'::double precision OR v_val = 'NaN'::double precision THEN
            RAISE EXCEPTION 'dizhi: cagr result is not finite' USING ERRCODE = '22023';
        END IF;
    EXCEPTION WHEN numeric_value_out_of_range OR invalid_argument_for_power_function OR division_by_zero THEN
        RAISE EXCEPTION 'dizhi: cagr result is not finite' USING ERRCODE = '22023';
    END;

    RETURN pg_catalog.round(pg_catalog.round(v_val::numeric, 15), 6);
END;
$fn$;

-- =========================================================================
-- Group D: Taiwan Uppercase Currency, Reconciliation & Day Proration (3)
-- =========================================================================

CREATE FUNCTION dizhi_tw_amount_upper(
    amount bigint
) RETURNS text
LANGUAGE plpgsql
IMMUTABLE STRICT PARALLEL SAFE
SET search_path = pg_catalog, pg_temp
AS $fn$
DECLARE
    v_digits text[] := ARRAY['零', '壹', '貳', '參', '肆', '伍', '陸', '柒', '捌', '玖'];
    v_small text[] := ARRAY['仟', '佰', '拾', ''];
    v_big text[] := ARRAY['', '萬', '億', '兆'];
    v_out text := '';
    v_n bigint;
    v_secs integer[];
    v_idx integer;
    v_sec integer;
    v_d integer[];
    v_pos integer;
    v_dig integer;
    v_emitted_any boolean := false;
    v_prev_section_zero boolean := false;
    v_sec_started boolean;
    v_internal_zero boolean;
BEGIN
    IF amount < -9999999999999999 OR amount > 9999999999999999 THEN
        RAISE EXCEPTION 'dizhi: amount must be between -9999999999999999 and 9999999999999999, got %', amount USING ERRCODE = '22023';
    END IF;
    IF amount = 0 THEN
        RETURN '零元整';
    END IF;

    IF amount < 0 THEN
        v_out := '負';
        v_n := -amount;
    ELSE
        v_n := amount;
    END IF;

    v_secs := ARRAY[
        (v_n % 10000)::integer,
        ((v_n / 10000) % 10000)::integer,
        ((v_n / 100000000) % 10000)::integer,
        ((v_n / 1000000000000) % 10000)::integer
    ];

    FOR v_idx IN REVERSE 4..1 LOOP
        v_sec := v_secs[v_idx];
        IF v_sec = 0 THEN
            IF v_emitted_any THEN
                v_prev_section_zero := true;
            END IF;
            CONTINUE;
        END IF;

        IF v_emitted_any AND (v_prev_section_zero OR v_sec < 1000) THEN
            v_out := v_out || '零';
        END IF;

        v_d := ARRAY[
            v_sec / 1000,
            (v_sec / 100) % 10,
            (v_sec / 10) % 10,
            v_sec % 10
        ];

        v_sec_started := false;
        v_internal_zero := false;
        FOR v_pos IN 1..4 LOOP
            v_dig := v_d[v_pos];
            IF v_dig = 0 THEN
                IF v_sec_started THEN
                    v_internal_zero := true;
                END IF;
            ELSE
                IF v_internal_zero THEN
                    v_out := v_out || '零';
                    v_internal_zero := false;
                END IF;
                v_out := v_out || v_digits[v_dig + 1] || v_small[v_pos];
                v_sec_started := true;
            END IF;
        END LOOP;

        v_out := v_out || v_big[v_idx];
        v_emitted_any := true;
        v_prev_section_zero := false;
    END LOOP;

    RETURN v_out || '元整';
END;
$fn$;

CREATE FUNCTION dizhi_reconcile_diff(
    expected numeric,
    actual numeric,
    tolerance numeric DEFAULT 0
) RETURNS jsonb
LANGUAGE plpgsql
IMMUTABLE STRICT PARALLEL SAFE
SET search_path = pg_catalog, pg_temp
AS $fn$
DECLARE
    v_diff numeric;
    v_abs_diff numeric;
    v_within boolean;
    v_status text;
BEGIN
    IF expected = 'NaN'::numeric OR expected = 'Infinity'::numeric OR expected = '-Infinity'::numeric
       OR actual = 'NaN'::numeric OR actual = 'Infinity'::numeric OR actual = '-Infinity'::numeric
       OR tolerance = 'NaN'::numeric OR tolerance = 'Infinity'::numeric OR tolerance = '-Infinity'::numeric THEN
        RAISE EXCEPTION 'dizhi: non-finite numeric value is not allowed' USING ERRCODE = '22023';
    END IF;
    IF tolerance < 0 THEN
        RAISE EXCEPTION 'dizhi: tolerance must be >= 0' USING ERRCODE = '22023';
    END IF;

    v_diff := actual - expected;
    v_abs_diff := pg_catalog.abs(v_diff);
    v_within := (v_abs_diff <= tolerance);
    IF v_within THEN
        v_status := 'MATCH';
    ELSIF v_diff > 0 THEN
        v_status := 'OVER';
    ELSE
        v_status := 'SHORT';
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'expected', expected,
        'actual', actual,
        'diff', v_diff,
        'abs_diff', v_abs_diff,
        'within_tolerance', v_within,
        'status', v_status
    );
END;
$fn$;

CREATE FUNCTION dizhi_prorate_days(
    amount numeric,
    used_days integer,
    total_days integer,
    scale integer DEFAULT 0
) RETURNS numeric
LANGUAGE plpgsql
IMMUTABLE STRICT PARALLEL SAFE
SET search_path = pg_catalog, pg_temp
AS $fn$
DECLARE
    v_pow10 numeric;
    v_unit numeric;
    v_num numeric;
    v_is_neg boolean;
    v_scaled numeric;
    v_q numeric;
    v_rem numeric;
BEGIN
    IF amount = 'NaN'::numeric OR amount = 'Infinity'::numeric OR amount = '-Infinity'::numeric THEN
        RAISE EXCEPTION 'dizhi: non-finite numeric value is not allowed' USING ERRCODE = '22023';
    END IF;
    IF used_days < 0 THEN
        RAISE EXCEPTION 'dizhi: used_days must be >= 0, got %', used_days USING ERRCODE = '22023';
    END IF;
    IF total_days < 1 THEN
        RAISE EXCEPTION 'dizhi: total_days must be >= 1, got %', total_days USING ERRCODE = '22023';
    END IF;
    IF scale < 0 OR scale > 6 THEN
        RAISE EXCEPTION 'dizhi: scale must be between 0 and 6, got %', scale USING ERRCODE = '22023';
    END IF;

    v_num := amount * used_days::numeric;
    IF v_num = 0 THEN
        RETURN pg_catalog.round(0::numeric, scale);
    END IF;

    v_is_neg := (v_num < 0);
    v_pow10 := ('1' || pg_catalog.repeat('0', scale))::numeric;
    v_unit := CASE WHEN scale = 0 THEN 1::numeric ELSE ('0.' || pg_catalog.repeat('0', scale - 1) || '1')::numeric END;
    v_scaled := pg_catalog.abs(v_num) * v_pow10;
    v_q := pg_catalog.div(v_scaled, total_days::numeric);
    v_rem := v_scaled - v_q * total_days::numeric;
    IF v_rem * 2 >= total_days::numeric THEN
        v_q := v_q + 1;
    END IF;
    RETURN (CASE WHEN v_is_neg AND v_q <> 0 THEN -v_q ELSE v_q END) * v_unit;
END;
$fn$;

-- dizhi_portable 0.1.0 -> 0.2.0
-- Adds dizhi_irr, dizhi_xirr and dizhi_mirr.

CREATE FUNCTION dizhi_portable_rate_npv(r numeric, cashflows numeric[], years numeric[])
RETURNS numeric
LANGUAGE plpgsql
IMMUTABLE STRICT PARALLEL SAFE
AS $fn$
DECLARE
    s numeric := 0;
    i integer;
BEGIN
    FOR i IN 1..pg_catalog.cardinality(cashflows) LOOP
        s := s + cashflows[i] / power(1 + r, years[i]);
    END LOOP;
    RETURN s;
END;
$fn$;

CREATE FUNCTION dizhi_portable_solve_rate(cashflows numeric[], years numeric[], guess numeric, label text)
RETURNS numeric
LANGUAGE plpgsql
IMMUTABLE STRICT PARALLEL SAFE
AS $fn$
DECLARE
    r numeric := guess;
    f numeric;
    d numeric;
    nxt numeric;
    i integer;
    iter integer;
    prev_r numeric;
    prev_f numeric;
    cur numeric;
    step numeric := 0.01;
    lo numeric;
    hi numeric;
    mid numeric;
    flo numeric;
    fm numeric;
    best_lo numeric;
    best_hi numeric;
    best_dist numeric;
    dist numeric;
BEGIN
    IF guess <= -1 THEN
        RAISE EXCEPTION 'dizhi: guess must be a finite rate > -1' USING ERRCODE = '22023';
    END IF;
    FOR iter IN 1..100 LOOP
        f := 0;
        FOR i IN 1..pg_catalog.cardinality(cashflows) LOOP
            f := f + cashflows[i] / power(1 + r, years[i]);
        END LOOP;
        d := 0;
        FOR i IN 1..pg_catalog.cardinality(cashflows) LOOP
            IF years[i] <> 0 THEN
                d := d + (-years[i]) * cashflows[i] / power(1 + r, years[i] + 1);
            END IF;
        END LOOP;
        EXIT WHEN d = 0;
        nxt := r - f / d;
        EXIT WHEN nxt <= -1;
        IF abs(nxt - r) <= 0.000000000001 * (1 + abs(nxt)) THEN
            RETURN round(nxt, 8);
        END IF;
        r := nxt;
    END LOOP;

    prev_r := -0.999999;
    prev_f := 0;
    FOR i IN 1..pg_catalog.cardinality(cashflows) LOOP
        prev_f := prev_f + cashflows[i] / power(1 + prev_r, years[i]);
    END LOOP;
    cur := prev_r;
    best_dist := NULL;
    WHILE cur < 1000000 LOOP
        cur := cur + step;
        IF cur > 10 THEN
            step := least(step * 1.5, 1000);
        END IF;
        f := 0;
        FOR i IN 1..pg_catalog.cardinality(cashflows) LOOP
            f := f + cashflows[i] / power(1 + cur, years[i]);
        END LOOP;
        IF prev_f = 0 THEN
            RETURN round(prev_r, 8);
        END IF;
        IF sign(prev_f) <> sign(f) THEN
            dist := abs((prev_r + cur) / 2 - guess);
            IF best_dist IS NULL OR dist < best_dist THEN
                best_dist := dist;
                best_lo := prev_r;
                best_hi := cur;
            END IF;
        END IF;
        prev_r := cur;
        prev_f := f;
    END LOOP;
    IF best_dist IS NULL THEN
        RAISE EXCEPTION 'dizhi: % did not converge to a rate > -1', label USING ERRCODE = '22023';
    END IF;
    lo := best_lo;
    hi := best_hi;
    flo := 0;
    FOR i IN 1..pg_catalog.cardinality(cashflows) LOOP
        flo := flo + cashflows[i] / power(1 + lo, years[i]);
    END LOOP;
    FOR iter IN 1..200 LOOP
        mid := (lo + hi) / 2;
        fm := 0;
        FOR i IN 1..pg_catalog.cardinality(cashflows) LOOP
            fm := fm + cashflows[i] / power(1 + mid, years[i]);
        END LOOP;
        IF fm = 0 OR abs(hi - lo) <= 0.00000000000001 * (1 + abs(mid)) THEN
            RETURN round(mid, 8);
        END IF;
        IF sign(flo) = sign(fm) THEN
            lo := mid;
            flo := fm;
        ELSE
            hi := mid;
        END IF;
    END LOOP;
    RETURN round((lo + hi) / 2, 8);
END;
$fn$;


CREATE FUNCTION dizhi_portable_call_solve(cashflows numeric[], years numeric[], guess numeric, label text)
RETURNS numeric
LANGUAGE plpgsql
IMMUTABLE STRICT PARALLEL SAFE
SET search_path = pg_catalog, pg_temp
AS $fn$
DECLARE
    sch text;
    result numeric;
BEGIN
    SELECT n.nspname INTO sch
    FROM pg_catalog.pg_proc p
    JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
    WHERE p.proname = 'dizhi_portable_solve_rate'
    ORDER BY p.oid
    LIMIT 1;
    EXECUTE pg_catalog.format('SELECT %I.dizhi_portable_solve_rate($1, $2, $3, $4)', sch)
        INTO result
        USING cashflows, years, guess, label;
    RETURN result;
END;
$fn$;

CREATE FUNCTION dizhi_irr(cashflows numeric[], guess numeric DEFAULT 0.1)
RETURNS numeric
LANGUAGE plpgsql
IMMUTABLE STRICT PARALLEL SAFE
SET search_path = pg_catalog, pg_temp
AS $fn$
DECLARE
    n integer;
    i integer;
    years numeric[];
    pos boolean := false;
    neg boolean := false;
BEGIN
    n := pg_catalog.cardinality(cashflows);
    IF n IS NULL OR n < 2 THEN
        RAISE EXCEPTION 'dizhi: cashflows must contain at least 2 cash flows' USING ERRCODE = '22023';
    END IF;
    IF n > 10000 THEN
        RAISE EXCEPTION 'dizhi: cashflows must contain at most 10000 cash flows' USING ERRCODE = '22023';
    END IF;
    FOR i IN 1..n LOOP
        IF cashflows[i] IS NULL THEN
            RAISE EXCEPTION 'dizhi: cashflows array must not contain NULL elements' USING ERRCODE = '22023';
        END IF;
        IF cashflows[i] > 0 THEN pos := true; END IF;
        IF cashflows[i] < 0 THEN neg := true; END IF;
        years := years || (i - 1)::numeric;
    END LOOP;
    IF NOT pos OR NOT neg THEN
        RAISE EXCEPTION 'dizhi: cashflows must contain at least one positive and one negative cash flow' USING ERRCODE = '22023';
    END IF;
    DECLARE
    sch text;
    result numeric;
BEGIN
    SELECT n.nspname INTO sch
    FROM pg_catalog.pg_proc p
    JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
    WHERE p.proname = 'dizhi_portable_solve_rate'
    ORDER BY p.oid
    LIMIT 1;
    EXECUTE 'SELECT ' || pg_catalog.quote_ident(sch) || '.dizhi_portable_solve_rate($1, $2, $3, $4)'
        INTO result
        USING cashflows, years, guess, 'irr';
    RETURN result;
END;
END;
$fn$;

CREATE FUNCTION dizhi_xirr(cashflows numeric[], dates date[], guess numeric DEFAULT 0.1)
RETURNS numeric
LANGUAGE plpgsql
IMMUTABLE STRICT PARALLEL SAFE
SET search_path = pg_catalog, pg_temp
AS $fn$
DECLARE
    n integer;
    nd integer;
    i integer;
    years numeric[];
    base date;
    pos boolean := false;
    neg boolean := false;
BEGIN
    n := pg_catalog.cardinality(cashflows);
    nd := pg_catalog.cardinality(dates);
    IF n IS DISTINCT FROM nd THEN
        RAISE EXCEPTION 'dizhi: cashflows and dates must have the same length, got % and %', coalesce(n, 0), coalesce(nd, 0) USING ERRCODE = '22023';
    END IF;
    IF n IS NULL OR n < 2 THEN
        RAISE EXCEPTION 'dizhi: cashflows must contain at least 2 cash flows' USING ERRCODE = '22023';
    END IF;
    SELECT min(d) INTO base FROM unnest(dates) AS d;
    FOR i IN 1..n LOOP
        IF cashflows[i] IS NULL THEN
            RAISE EXCEPTION 'dizhi: cashflows array must not contain NULL elements' USING ERRCODE = '22023';
        END IF;
        IF dates[i] IS NULL THEN
            RAISE EXCEPTION 'dizhi: dates array must not contain NULL elements' USING ERRCODE = '22023';
        END IF;
        IF NOT isfinite(dates[i]) THEN
            RAISE EXCEPTION 'dizhi: dates array must not contain infinity or -infinity' USING ERRCODE = '22023';
        END IF;
        IF cashflows[i] > 0 THEN pos := true; END IF;
        IF cashflows[i] < 0 THEN neg := true; END IF;
        years := years || ((dates[i] - base)::numeric / 365);
    END LOOP;
    IF NOT pos OR NOT neg THEN
        RAISE EXCEPTION 'dizhi: cashflows must contain at least one positive and one negative cash flow' USING ERRCODE = '22023';
    END IF;
    DECLARE
    sch text;
    result numeric;
BEGIN
    SELECT n.nspname INTO sch
    FROM pg_catalog.pg_proc p
    JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
    WHERE p.proname = 'dizhi_portable_solve_rate'
    ORDER BY p.oid
    LIMIT 1;
    EXECUTE 'SELECT ' || pg_catalog.quote_ident(sch) || '.dizhi_portable_solve_rate($1, $2, $3, $4)'
        INTO result
        USING cashflows, years, guess, 'xirr';
    RETURN result;
END;
END;
$fn$;

CREATE FUNCTION dizhi_mirr(cashflows numeric[], finance_rate numeric, reinvest_rate numeric)
RETURNS numeric
LANGUAGE plpgsql
IMMUTABLE STRICT PARALLEL SAFE
SET search_path = pg_catalog, pg_temp
AS $fn$
DECLARE
    n integer;
    i integer;
    pv numeric := 0;
    fv numeric := 0;
    pos boolean := false;
    neg boolean := false;
BEGIN
    n := pg_catalog.cardinality(cashflows);
    IF n IS NULL OR n < 2 THEN
        RAISE EXCEPTION 'dizhi: cashflows must contain at least 2 cash flows' USING ERRCODE = '22023';
    END IF;
    IF finance_rate <= -1 THEN
        RAISE EXCEPTION 'dizhi: finance_rate must be a finite rate > -1' USING ERRCODE = '22023';
    END IF;
    IF reinvest_rate <= -1 THEN
        RAISE EXCEPTION 'dizhi: reinvest_rate must be a finite rate > -1' USING ERRCODE = '22023';
    END IF;
    FOR i IN 1..n LOOP
        IF cashflows[i] IS NULL THEN
            RAISE EXCEPTION 'dizhi: cashflows array must not contain NULL elements' USING ERRCODE = '22023';
        END IF;
        IF cashflows[i] > 0 THEN
            pos := true;
            fv := fv + cashflows[i] * power(1 + reinvest_rate, (n - i)::numeric);
        ELSIF cashflows[i] < 0 THEN
            neg := true;
            pv := pv + cashflows[i] / power(1 + finance_rate, (i - 1)::numeric);
        END IF;
    END LOOP;
    IF NOT pos OR NOT neg THEN
        RAISE EXCEPTION 'dizhi: cashflows must contain at least one positive and one negative cash flow' USING ERRCODE = '22023';
    END IF;
    RETURN round(power(fv / -pv, 1::numeric / (n - 1)) - 1, 8);
END;
$fn$;
$_dizhi_portable_$
);
