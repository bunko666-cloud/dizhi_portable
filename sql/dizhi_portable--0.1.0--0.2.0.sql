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
