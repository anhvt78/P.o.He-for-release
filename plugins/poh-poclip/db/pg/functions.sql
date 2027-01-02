-- Các hàm SQLite mà mã đang dùng, viết lại trên PostgreSQL. Tạo trong cùng schema với dữ liệu công ty.
CREATE FUNCTION poh_ts(v text, VARIADIC mods text[]) RETURNS timestamp LANGUAGE plpgsql STABLE AS $f$
DECLARE t timestamp; m text; n int;
BEGIN
  IF v IS NULL THEN RETURN NULL; END IF;
  IF lower(v) = 'now' THEN t := statement_timestamp() AT TIME ZONE 'UTC';
  ELSIF v ~ '^\d{4}-\d\d-\d\d([ T]\d\d:\d\d(:\d\d(\.\d+)?)?)?(Z|[+-]\d\d:\d\d)?$' THEN
    BEGIN t := v::timestamptz AT TIME ZONE 'UTC'; EXCEPTION WHEN others THEN RETURN NULL; END;
  ELSIF v ~ '^-?\d+(\.\d+)?$' THEN
    IF 'unixepoch' = ANY(mods) THEN t := to_timestamp(v::float8) AT TIME ZONE 'UTC';
    ELSE t := timestamp '2000-01-01 12:00:00' + (v::float8 - 2451545.0) * interval '1 day'; END IF;
  ELSE RETURN NULL; END IF;
  FOREACH m IN ARRAY mods LOOP
    m := lower(trim(m));
    IF m IS NULL THEN RETURN NULL;
    ELSIF m IN ('unixepoch', 'utc', 'subsec') THEN NULL;
    ELSIF m = 'localtime' THEN t := t + coalesce(nullif(current_setting('poh.utc_offset', true), ''), '0')::int * interval '1 second';      -- giờ của máy đang chạy P.O.He, không phải của máy PostgreSQL
    ELSIF m LIKE 'start of %' THEN t := date_trunc(substr(m, 10), t);
    ELSIF m LIKE 'weekday %' THEN n := substr(m, 9)::int; t := t + ((n - extract(dow FROM t)::int + 7) % 7) * interval '1 day';
    ELSIF m ~ '^[+-]?\d+(\.\d+)?\s*(second|minute|hour|day|month|year)s?$' THEN t := t + m::interval;
    ELSE RETURN NULL; END IF;
  END LOOP;
  RETURN t;
END $f$;
CREATE FUNCTION poh_strftime(fmt text, v text, VARIADIC mods text[] DEFAULT '{}') RETURNS text LANGUAGE plpgsql STABLE AS $f$
DECLARE t timestamp; o text := ''; i int := 1; c text;
BEGIN
  t := date_trunc('milliseconds', poh_ts(v, VARIADIC mods));
  IF t IS NULL OR fmt IS NULL THEN RETURN NULL; END IF;
  WHILE i <= length(fmt) LOOP
    c := substr(fmt, i, 1);
    IF c <> '%' THEN o := o || c; i := i + 1; CONTINUE; END IF;
    c := substr(fmt, i + 1, 1); i := i + 2;
    o := o || CASE c WHEN 'Y' THEN to_char(t, 'YYYY') WHEN 'm' THEN to_char(t, 'MM') WHEN 'd' THEN to_char(t, 'DD')
      WHEN 'H' THEN to_char(t, 'HH24') WHEN 'M' THEN to_char(t, 'MI') WHEN 'S' THEN to_char(t, 'SS') WHEN 'f' THEN to_char(t, 'SS.MS')
      WHEN 's' THEN floor(extract(epoch FROM t))::bigint::text WHEN 'w' THEN extract(dow FROM t)::int::text WHEN 'j' THEN to_char(t, 'DDD')
      WHEN 'F' THEN to_char(t, 'YYYY-MM-DD') WHEN 'T' THEN to_char(t, 'HH24:MI:SS')
      WHEN 'W' THEN lpad(((extract(doy FROM t)::int + 6 - (extract(dow FROM t)::int + 6) % 7) / 7)::text, 2, '0') WHEN '%' THEN '%' ELSE NULL END;
  END LOOP;
  RETURN o;
END $f$;
CREATE FUNCTION poh_datetime(v text, VARIADIC mods text[] DEFAULT '{}') RETURNS text LANGUAGE sql STABLE AS $f$ SELECT to_char(poh_ts(v, VARIADIC mods), 'YYYY-MM-DD HH24:MI:SS') $f$;
CREATE FUNCTION poh_date(v text, VARIADIC mods text[] DEFAULT '{}') RETURNS text LANGUAGE sql STABLE AS $f$ SELECT to_char(poh_ts(v, VARIADIC mods), 'YYYY-MM-DD') $f$;
CREATE FUNCTION poh_time(v text, VARIADIC mods text[] DEFAULT '{}') RETURNS text LANGUAGE sql STABLE AS $f$ SELECT to_char(poh_ts(v, VARIADIC mods), 'HH24:MI:SS') $f$;
CREATE FUNCTION poh_julianday(v text, VARIADIC mods text[] DEFAULT '{}') RETURNS float8 LANGUAGE sql STABLE AS $f$
  SELECT (extract(epoch FROM date_trunc('milliseconds', poh_ts(v, VARIADIC mods))) / 86400.0 + 2440587.5)::float8 $f$;
-- Ngày giờ tính từ cột số (giờ Unix, số ngày Julian)
CREATE FUNCTION poh_datetime(v float8, VARIADIC mods text[] DEFAULT '{}') RETURNS text LANGUAGE sql STABLE AS $f$ SELECT poh_datetime(v::text, VARIADIC mods) $f$;
CREATE FUNCTION poh_date(v float8, VARIADIC mods text[] DEFAULT '{}') RETURNS text LANGUAGE sql STABLE AS $f$ SELECT poh_date(v::text, VARIADIC mods) $f$;
CREATE FUNCTION poh_time(v float8, VARIADIC mods text[] DEFAULT '{}') RETURNS text LANGUAGE sql STABLE AS $f$ SELECT poh_time(v::text, VARIADIC mods) $f$;
CREATE FUNCTION poh_julianday(v float8, VARIADIC mods text[] DEFAULT '{}') RETURNS float8 LANGUAGE sql STABLE AS $f$ SELECT poh_julianday(v::text, VARIADIC mods) $f$;
CREATE FUNCTION poh_strftime(fmt text, v float8, VARIADIC mods text[] DEFAULT '{}') RETURNS text LANGUAGE sql STABLE AS $f$ SELECT poh_strftime(fmt, v::text, VARIADIC mods) $f$;
CREATE FUNCTION poh_json_extract(v text, p text) RETURNS text LANGUAGE plpgsql IMMUTABLE AS $f$
DECLARE r jsonb;
BEGIN
  IF v IS NULL OR p IS NULL THEN RETURN NULL; END IF;
  r := jsonb_path_query_first(v::jsonb, p::jsonpath);
  RETURN CASE jsonb_typeof(r) WHEN 'null' THEN NULL WHEN 'boolean' THEN CASE WHEN r::text = 'true' THEN '1' ELSE '0' END ELSE r #>> '{}' END;
END $f$;
CREATE FUNCTION poh_json_valid(v text) RETURNS boolean LANGUAGE plpgsql IMMUTABLE AS $f$   -- «IS JSON» chỉ có từ PostgreSQL 16; Ubuntu 22.04 cài bản 14, Debian 12 cài bản 15
BEGIN
  IF v IS NULL THEN RETURN NULL; END IF;
  PERFORM v::json;
  RETURN true;
EXCEPTION WHEN data_exception THEN RETURN false;
END $f$;
CREATE FUNCTION poh_json_insert(v text, p text, x text) RETURNS text LANGUAGE plpgsql IMMUTABLE AS $f$
BEGIN
  IF p = '$[#]' THEN RETURN (v::jsonb || to_jsonb(ARRAY[x]))::text; END IF;   -- thêm vào cuối danh sách; dạng khác chưa có nơi dùng
  RAISE EXCEPTION 'json_insert chưa hỗ trợ đường dẫn %', p USING ERRCODE = 'feature_not_supported';
END $f$;
CREATE FUNCTION poh_zeroblob(n bigint) RETURNS bytea LANGUAGE sql IMMUTABLE AS $f$ SELECT decode(repeat('00', n::int), 'hex') $f$;
CREATE FUNCTION poh_num(v text) RETURNS float8 LANGUAGE sql IMMUTABLE AS $f$ SELECT CASE WHEN v IS NULL THEN NULL ELSE coalesce(substring(v FROM '^\s*([+-]?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)')::float8, 0) END $f$;
CREATE FUNCTION poh_char(VARIADIC c bigint[]) RETURNS text LANGUAGE sql IMMUTABLE AS $f$ SELECT string_agg(chr(x::int), '' ORDER BY n) FROM unnest(c) WITH ORDINALITY u(x, n) $f$;
CREATE FUNCTION poh_json_steps(p text) RETURNS text[] LANGUAGE sql IMMUTABLE AS $f$   -- '$.a."b.c"[0]' → {a,b.c,0}
  SELECT coalesce(array_agg(coalesce(m[1], m[2], m[3]) ORDER BY n), '{}') FROM regexp_matches(substr(p, 2), '\."([^"]*)"|\.([^.\[]+)|\[(\d+)\]', 'g') WITH ORDINALITY x(m, n) $f$;
CREATE FUNCTION poh_json_put(v text, p text, x jsonb) RETURNS text LANGUAGE sql IMMUTABLE AS $f$ SELECT jsonb_set(v::jsonb, poh_json_steps(p), coalesce(x, 'null'), true)::text $f$;
CREATE FUNCTION poh_json_set(v text, p text, x text) RETURNS text LANGUAGE sql IMMUTABLE AS $f$ SELECT poh_json_put(v, p, to_jsonb(x)) $f$;
CREATE FUNCTION poh_json_set(v text, p text, x bigint) RETURNS text LANGUAGE sql IMMUTABLE AS $f$ SELECT poh_json_put(v, p, to_jsonb(x)) $f$;
CREATE FUNCTION poh_json_set(v text, p text, x float8) RETURNS text LANGUAGE sql IMMUTABLE AS $f$ SELECT poh_json_put(v, p, to_jsonb(x)) $f$;
CREATE FUNCTION poh_json_set(v text, p text, x jsonb) RETURNS text LANGUAGE sql IMMUTABLE AS $f$ SELECT poh_json_put(v, p, x) $f$;
CREATE FUNCTION poh_json_remove(v text, VARIADIC p text[]) RETURNS text LANGUAGE plpgsql IMMUTABLE AS $f$
DECLARE r jsonb := v::jsonb; k text;
BEGIN
  FOREACH k IN ARRAY p LOOP r := r #- poh_json_steps(k); END LOOP;
  RETURN r::text;
END $f$;
CREATE FUNCTION poh_json_type(v text, p text DEFAULT '$') RETURNS text LANGUAGE sql IMMUTABLE AS $f$
  SELECT CASE jsonb_typeof(e) WHEN 'string' THEN 'text' WHEN 'boolean' THEN e::text WHEN 'number' THEN CASE WHEN e::text ~ '[.eE]' THEN 'real' ELSE 'integer' END ELSE jsonb_typeof(e) END
  FROM (SELECT v::jsonb #> poh_json_steps(p) AS e) x $f$;
CREATE FUNCTION poh_typeof(v anyelement) RETURNS text LANGUAGE sql IMMUTABLE AS $f$
  SELECT CASE WHEN v IS NULL THEN 'null' ELSE CASE pg_typeof(v)::text WHEN 'bigint' THEN 'integer' WHEN 'integer' THEN 'integer' WHEN 'double precision' THEN 'real' WHEN 'numeric' THEN 'real'
    WHEN 'bytea' THEN 'blob' ELSE 'text' END END $f$;
CREATE FUNCTION pragma_table_info(t text) RETURNS TABLE (cid bigint, name text, type text, "notnull" bigint, dflt_value text, pk bigint) LANGUAGE sql STABLE AS $f$
  SELECT row_number() OVER (ORDER BY a.attnum) - 1, a.attname::text,
    CASE format_type(a.atttypid, NULL) WHEN 'bigint' THEN 'INTEGER' WHEN 'double precision' THEN 'REAL' WHEN 'bytea' THEN 'BLOB' ELSE 'TEXT' END, a.attnotnull::int::bigint,
    regexp_replace(pg_get_expr(d.adbin, d.adrelid), '::[a-z ]+$', ''),
    coalesce((SELECT array_position(i.indkey::int2[], a.attnum) + 1 FROM pg_index i WHERE i.indrelid = a.attrelid AND i.indisprimary), 0)::bigint
  FROM pg_attribute a LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
  WHERE a.attrelid = to_regclass(t) AND a.attnum > 0 AND NOT a.attisdropped AND a.attname <> 'rowid' $f$;
CREATE FUNCTION poh_json_each(v text) RETURNS TABLE (key text, value text) LANGUAGE sql IMMUTABLE AS $f$
  SELECT (n - 1)::text, CASE jsonb_typeof(e) WHEN 'null' THEN NULL ELSE e #>> '{}' END FROM jsonb_array_elements(CASE jsonb_typeof(v::jsonb) WHEN 'array' THEN v::jsonb END) WITH ORDINALITY x(e, n)
  UNION ALL
  SELECT k, CASE jsonb_typeof(e) WHEN 'null' THEN NULL ELSE e #>> '{}' END FROM jsonb_each(CASE jsonb_typeof(v::jsonb) WHEN 'object' THEN v::jsonb END) y(k, e) $f$;
-- CAST(x AS INTEGER) của SQLite bỏ phần lẻ (PostgreSQL thì làm tròn) và đọc phần số đứng đầu chuỗi.
CREATE FUNCTION poh_int(v float8) RETURNS bigint LANGUAGE sql IMMUTABLE AS $f$ SELECT trunc(v)::bigint $f$;
CREATE FUNCTION poh_int(v numeric) RETURNS bigint LANGUAGE sql IMMUTABLE AS $f$ SELECT trunc(v)::bigint $f$;
CREATE FUNCTION poh_int(v bigint) RETURNS bigint LANGUAGE sql IMMUTABLE AS $f$ SELECT v $f$;
CREATE FUNCTION poh_int(v boolean) RETURNS bigint LANGUAGE sql IMMUTABLE AS $f$ SELECT v::int::bigint $f$;
CREATE FUNCTION poh_int(v text) RETURNS bigint LANGUAGE sql IMMUTABLE AS $f$ SELECT CASE WHEN v IS NULL THEN NULL ELSE coalesce(substring(v FROM '^\s*([+-]?\d+)')::bigint, 0) END $f$;
CREATE FUNCTION poh_substr(v text, s bigint) RETURNS text LANGUAGE sql IMMUTABLE AS $f$ SELECT CASE WHEN s < 0 THEN right(v, (-s)::int) ELSE substr(v, s::int) END $f$;
CREATE FUNCTION poh_substr(v text, s bigint, n bigint) RETURNS text LANGUAGE sql IMMUTABLE AS $f$ SELECT CASE WHEN s < 0 THEN left(right(v, (-s)::int), n::int) ELSE substr(v, s::int, n::int) END $f$;
CREATE FUNCTION poh_round(v float8) RETURNS float8 LANGUAGE sql IMMUTABLE AS $f$ SELECT round(v::numeric)::float8 $f$;
CREATE FUNCTION poh_round(v float8, n bigint) RETURNS float8 LANGUAGE sql IMMUTABLE AS $f$ SELECT round(v::numeric, n::int)::float8 $f$;
CREATE FUNCTION poh_randomblob(n bigint) RETURNS bytea LANGUAGE sql VOLATILE AS $f$ SELECT substring(uuid_send(gen_random_uuid()) || uuid_send(gen_random_uuid()) FROM 1 FOR n::int) $f$;
CREATE FUNCTION poh_hex(v bytea) RETURNS text LANGUAGE sql IMMUTABLE AS $f$ SELECT upper(encode(v, 'hex')) $f$;
CREATE FUNCTION poh_sum_bool(a bigint, b boolean) RETURNS bigint LANGUAGE sql IMMUTABLE AS $f$ SELECT CASE WHEN b IS NULL THEN a ELSE coalesce(a, 0) + b::int END $f$;
CREATE AGGREGATE sum(boolean) (SFUNC = poh_sum_bool, STYPE = bigint);
CREATE FUNCTION poh_gc(a text, v text, s text) RETURNS text LANGUAGE sql IMMUTABLE AS $f$ SELECT CASE WHEN v IS NULL THEN a WHEN a IS NULL THEN v ELSE a || s || v END $f$;
CREATE FUNCTION poh_gc(a text, v text) RETURNS text LANGUAGE sql IMMUTABLE AS $f$ SELECT CASE WHEN v IS NULL THEN a WHEN a IS NULL THEN v ELSE a || ',' || v END $f$;
CREATE AGGREGATE poh_group_concat(text) (SFUNC = poh_gc, STYPE = text);
CREATE AGGREGATE poh_group_concat(text, text) (SFUNC = poh_gc, STYPE = text);
CREATE TABLE poh_meta (key text PRIMARY KEY, value text);
CREATE TABLE poh_objects (type text, name text, tbl_name text, sql text);
CREATE VIEW sqlite_master AS
  SELECT CASE c.relkind WHEN 'r' THEN 'table' WHEN 'v' THEN 'view' ELSE 'index' END AS type, c.relname::text AS name,
         coalesce((SELECT t.relname::text FROM pg_index i JOIN pg_class t ON t.oid = i.indrelid WHERE i.indexrelid = c.oid), c.relname::text) AS tbl_name,
         (SELECT o.sql FROM poh_objects o WHERE o.name = c.relname LIMIT 1) AS sql, 0::bigint AS rootpage
  FROM pg_class c WHERE c.relnamespace = current_schema()::regnamespace AND c.relkind IN ('r', 'v', 'i')
    AND c.relname NOT IN ('poh_meta', 'poh_objects', 'sqlite_master', 'poh_meta_pkey') AND c.relname NOT LIKE 'poh\_tim%'
  UNION ALL
  SELECT 'trigger', g.tgname::text, c.relname::text, (SELECT o.sql FROM poh_objects o WHERE o.name = g.tgname LIMIT 1), 0
  FROM pg_trigger g JOIN pg_class c ON c.oid = g.tgrelid WHERE c.relnamespace = current_schema()::regnamespace AND NOT g.tgisinternal AND g.tgname NOT LIKE 'poh\_tim%';
