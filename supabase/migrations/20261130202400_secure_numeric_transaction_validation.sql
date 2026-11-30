BEGIN;

DO $preflight$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM public.jenis_sampah
        WHERE harga_per_kg IS NULL
           OR harga_per_kg < 0
           OR harga_per_kg::text IN ('NaN', 'Infinity', '-Infinity')
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '23514',
            MESSAGE = 'Preflight gagal: harga jenis sampah mengandung nilai null, negatif, atau non-finite.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.detail_setoran
        WHERE berat IS NULL
           OR berat <= 0
           OR berat::text IN ('NaN', 'Infinity', '-Infinity')
           OR harga_per_kg IS NULL
           OR harga_per_kg < 0
           OR harga_per_kg::text IN ('NaN', 'Infinity', '-Infinity')
           OR subtotal IS NULL
           OR subtotal < 0
           OR subtotal::text IN ('NaN', 'Infinity', '-Infinity')
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '23514',
            MESSAGE = 'Preflight gagal: detail setoran mengandung berat, harga, atau subtotal yang tidak valid.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.setoran
        WHERE total_berat IS NULL
           OR total_berat <= 0
           OR total_berat::text IN ('NaN', 'Infinity', '-Infinity')
           OR total_harga IS NULL
           OR total_harga < 0
           OR total_harga::text IN ('NaN', 'Infinity', '-Infinity')
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '23514',
            MESSAGE = 'Preflight gagal: total berat atau harga setoran mengandung nilai tidak valid.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.penarikan
        WHERE jumlah IS NULL
           OR jumlah <= 0
           OR jumlah::text IN ('NaN', 'Infinity', '-Infinity')
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '23514',
            MESSAGE = 'Preflight gagal: nominal penarikan mengandung nilai null, tidak positif, atau non-finite.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.profiles
        WHERE saldo IS NULL
           OR saldo < 0
           OR saldo::text IN ('NaN', 'Infinity', '-Infinity')
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '23514',
            MESSAGE = 'Preflight gagal: saldo legacy profil mengandung nilai null, negatif, atau non-finite.';
    END IF;

    IF EXISTS (
        WITH deposits AS (
            SELECT s.nasabah_id, SUM(s.total_harga) AS total
            FROM public.setoran AS s
            WHERE s.status = 'disetujui'
            GROUP BY s.nasabah_id
        ),
        withdrawals AS (
            SELECT p.nasabah_id, SUM(p.jumlah) AS total
            FROM public.penarikan AS p
            WHERE p.status IN ('menunggu', 'disetujui')
            GROUP BY p.nasabah_id
        )
        SELECT 1
        FROM public.profiles AS profile
        LEFT JOIN deposits ON deposits.nasabah_id = profile.id
        LEFT JOIN withdrawals ON withdrawals.nasabah_id = profile.id
        WHERE profile.role = 'nasabah'
          AND (
              (COALESCE(deposits.total, 0) - COALESCE(withdrawals.total, 0)) < 0
              OR (COALESCE(deposits.total, 0) - COALESCE(withdrawals.total, 0))::text
                    IN ('NaN', 'Infinity', '-Infinity')
          )
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '23514',
            MESSAGE = 'Preflight gagal: saldo ledger nasabah negatif atau non-finite; rekonsiliasi data sebelum migration.';
    END IF;
END;
$preflight$;

ALTER TABLE public.jenis_sampah
    ADD CONSTRAINT jenis_sampah_harga_finite_nonnegative_check
    CHECK (
        harga_per_kg IS NOT NULL
        AND harga_per_kg::text NOT IN ('NaN', 'Infinity', '-Infinity')
        AND harga_per_kg >= 0
    );

ALTER TABLE public.detail_setoran
    ADD CONSTRAINT detail_setoran_numeric_finite_nonnegative_check
    CHECK (
        berat IS NOT NULL
        AND berat::text NOT IN ('NaN', 'Infinity', '-Infinity')
        AND berat > 0
        AND harga_per_kg IS NOT NULL
        AND harga_per_kg::text NOT IN ('NaN', 'Infinity', '-Infinity')
        AND harga_per_kg >= 0
        AND subtotal IS NOT NULL
        AND subtotal::text NOT IN ('NaN', 'Infinity', '-Infinity')
        AND subtotal >= 0
    );

ALTER TABLE public.setoran
    ADD CONSTRAINT setoran_numeric_finite_nonnegative_check
    CHECK (
        total_berat IS NOT NULL
        AND total_berat::text NOT IN ('NaN', 'Infinity', '-Infinity')
        AND total_berat > 0
        AND total_harga IS NOT NULL
        AND total_harga::text NOT IN ('NaN', 'Infinity', '-Infinity')
        AND total_harga >= 0
    );

ALTER TABLE public.penarikan
    ADD CONSTRAINT penarikan_jumlah_finite_positive_check
    CHECK (
        jumlah IS NOT NULL
        AND jumlah::text NOT IN ('NaN', 'Infinity', '-Infinity')
        AND jumlah > 0
    );

ALTER TABLE public.profiles
    ADD CONSTRAINT profiles_saldo_finite_nonnegative_check
    CHECK (
        saldo IS NOT NULL
        AND saldo::text NOT IN ('NaN', 'Infinity', '-Infinity')
        AND saldo >= 0
    );

CREATE OR REPLACE FUNCTION public.ajukan_penarikan (
  p_jumlah numeric
)
  RETURNS public.penarikan
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
DECLARE
    v_user_id uuid := (SELECT auth.uid());
    v_role text;
    v_saldo numeric;
    v_penarikan public.penarikan;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION USING
            ERRCODE = '28000',
            MESSAGE = 'Sesi autentikasi diperlukan.';
    END IF;

    IF p_jumlah IS NULL
       OR p_jumlah <= 0
       OR p_jumlah::text IN ('NaN', 'Infinity', '-Infinity') THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE = 'Nominal penarikan harus lebih besar dari nol dan valid.';
    END IF;

    SELECT lower(btrim(profile.role::text))
    INTO v_role
    FROM public.profiles AS profile
    WHERE profile.id = v_user_id
    FOR UPDATE;

    IF NOT FOUND OR v_role IS DISTINCT FROM 'nasabah' THEN
        RAISE EXCEPTION USING
            ERRCODE = '42501',
            MESSAGE = 'Hanya nasabah yang dapat melakukan penarikan.';
    END IF;

    SELECT
        COALESCE((
            SELECT SUM(s.total_harga)
            FROM public.setoran AS s
            WHERE s.nasabah_id = v_user_id
              AND s.status = 'disetujui'
        ), 0)
        -
        COALESCE((
            SELECT SUM(w.jumlah)
            FROM public.penarikan AS w
            WHERE w.nasabah_id = v_user_id
              AND w.status IN ('menunggu', 'disetujui')
        ), 0)
    INTO v_saldo;

    IF v_saldo IS NULL
       OR v_saldo::text IN ('NaN', 'Infinity', '-Infinity') THEN
        RAISE EXCEPTION USING
            ERRCODE = '22003',
            MESSAGE = 'Saldo hasil perhitungan tidak valid.';
    END IF;

    IF v_saldo < 0 THEN
        RAISE EXCEPTION USING
            ERRCODE = '23514',
            MESSAGE = 'Saldo ledger negatif; penarikan tidak dapat diproses.';
    END IF;

    IF p_jumlah > v_saldo THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE = 'Saldo tersedia tidak mencukupi.';
    END IF;

    INSERT INTO public.penarikan (
        nasabah_id,
        jumlah,
        tanggal_penarikan,
        status,
        status_pembayaran,
        created_at
    )
    VALUES (
        v_user_id,
        p_jumlah,
        CURRENT_TIMESTAMP,
        'menunggu',
        'menunggu',
        CURRENT_TIMESTAMP
    )
    RETURNING * INTO v_penarikan;

    RETURN v_penarikan;
END;
$function$;

CREATE OR REPLACE FUNCTION public.saldo_tersedia()
  RETURNS numeric
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
DECLARE
    v_user_id uuid := (SELECT auth.uid());
    v_role text;
    v_saldo numeric;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION USING
            ERRCODE = '28000',
            MESSAGE = 'Sesi autentikasi diperlukan.';
    END IF;

    SELECT lower(btrim(p.role::text))
    INTO v_role
    FROM public.profiles AS p
    WHERE p.id = v_user_id;

    IF v_role IS DISTINCT FROM 'nasabah' THEN
        RAISE EXCEPTION USING
            ERRCODE = '42501',
            MESSAGE = 'Saldo hanya tersedia untuk nasabah.';
    END IF;

    SELECT
        COALESCE((
            SELECT SUM(s.total_harga)
            FROM public.setoran AS s
            WHERE s.nasabah_id = v_user_id
              AND s.status = 'disetujui'
        ), 0)
        -
        COALESCE((
            SELECT SUM(p.jumlah)
            FROM public.penarikan AS p
            WHERE p.nasabah_id = v_user_id
              AND p.status IN ('menunggu', 'disetujui')
        ), 0)
    INTO v_saldo;

    IF v_saldo IS NULL
       OR v_saldo::text IN ('NaN', 'Infinity', '-Infinity') THEN
        RAISE EXCEPTION USING
            ERRCODE = '22003',
            MESSAGE = 'Saldo hasil perhitungan tidak valid.';
    END IF;

    IF v_saldo < 0 THEN
        RAISE EXCEPTION USING
            ERRCODE = '23514',
            MESSAGE = 'Saldo ledger negatif; hubungi administrator.';
    END IF;

    RETURN v_saldo;
END;
$function$;

CREATE OR REPLACE FUNCTION public.rekap_saldo_nasabah()
  RETURNS TABLE (nasabah_id uuid, saldo numeric)
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_admin() THEN
        RAISE EXCEPTION USING
            ERRCODE = '42501',
            MESSAGE = 'Hanya admin yang dapat melihat rekap saldo nasabah.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM (
            SELECT
                profile.id,
                COALESCE(deposits.total, 0) - COALESCE(withdrawals.total, 0) AS balance
            FROM public.profiles AS profile
            LEFT JOIN (
                SELECT s.nasabah_id, SUM(s.total_harga) AS total
                FROM public.setoran AS s
                WHERE s.status = 'disetujui'
                GROUP BY s.nasabah_id
            ) AS deposits ON deposits.nasabah_id = profile.id
            LEFT JOIN (
                SELECT p.nasabah_id, SUM(p.jumlah) AS total
                FROM public.penarikan AS p
                WHERE p.status IN ('menunggu', 'disetujui')
                GROUP BY p.nasabah_id
            ) AS withdrawals ON withdrawals.nasabah_id = profile.id
            WHERE profile.role = 'nasabah'
        ) AS balances
        WHERE balances.balance IS NULL
           OR balances.balance::text IN ('NaN', 'Infinity', '-Infinity')
           OR balances.balance < 0
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '22003',
            MESSAGE = 'Terdapat saldo ledger negatif atau non-finite; rekap saldo dibatalkan.';
    END IF;

    RETURN QUERY
    SELECT
        profile.id,
        COALESCE(deposits.total, 0) - COALESCE(withdrawals.total, 0)
    FROM public.profiles AS profile
    LEFT JOIN (
        SELECT s.nasabah_id, SUM(s.total_harga) AS total
        FROM public.setoran AS s
        WHERE s.status = 'disetujui'
        GROUP BY s.nasabah_id
    ) AS deposits ON deposits.nasabah_id = profile.id
    LEFT JOIN (
        SELECT p.nasabah_id, SUM(p.jumlah) AS total
        FROM public.penarikan AS p
        WHERE p.status IN ('menunggu', 'disetujui')
        GROUP BY p.nasabah_id
    ) AS withdrawals ON withdrawals.nasabah_id = profile.id
    WHERE profile.role = 'nasabah';
END;
$function$;

COMMIT;
