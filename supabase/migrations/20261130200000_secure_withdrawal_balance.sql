BEGIN;

REVOKE UPDATE ON TABLE public.profiles FROM PUBLIC, anon, authenticated;
REVOKE UPDATE (id, nama, email, nomor_telepon, alamat, role, created_at, saldo)
  ON TABLE public.profiles FROM PUBLIC, anon, authenticated;
GRANT UPDATE (nama, email, nomor_telepon, alamat)
  ON TABLE public.profiles TO authenticated;
REVOKE SELECT ON TABLE public.profiles FROM PUBLIC, anon, authenticated;
REVOKE SELECT (id, nama, email, nomor_telepon, alamat, role, created_at, saldo)
  ON TABLE public.profiles FROM PUBLIC, anon, authenticated;
GRANT SELECT (id, nama, role)
  ON TABLE public.profiles TO authenticated;

COMMENT ON COLUMN public.profiles.saldo IS
  'Kolom legacy; saldo tersedia dihitung dari setoran disetujui dikurangi penarikan menunggu atau disetujui.';

DROP POLICY "penarikan_select" ON public.penarikan;
CREATE POLICY "penarikan_select" ON public.penarikan
  FOR SELECT
  TO authenticated
  USING (
      public.is_admin()
      OR nasabah_id = (SELECT auth.uid())
      OR (
          public.is_petugas()
          AND status = 'disetujui'
          AND status_pembayaran = 'menunggu'
      )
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

REVOKE ALL ON FUNCTION public.ajukan_penarikan(numeric)
  FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.ajukan_penarikan(numeric)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.guard_penarikan_balance_change()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
DECLARE
    v_user_id uuid := (SELECT auth.uid());
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF NEW.status IS DISTINCT FROM 'menunggu'
           OR NEW.status_pembayaran IS DISTINCT FROM 'menunggu'
           OR NEW.nasabah_id IS DISTINCT FROM v_user_id
           OR NEW.petugas_pembayar_id IS NOT NULL
           OR NEW.dibayar_at IS NOT NULL
           OR NOT EXISTS (
               SELECT 1
               FROM public.profiles AS p
               WHERE p.id = v_user_id
                 AND p.role = 'nasabah'
           ) THEN
            RAISE EXCEPTION USING
                ERRCODE = '42501',
                MESSAGE = 'Penarikan harus dibuat melalui fungsi pengajuan yang sah.';
        END IF;

        RETURN NEW;
    END IF;

    IF NEW.id IS DISTINCT FROM OLD.id
       OR NEW.nasabah_id IS DISTINCT FROM OLD.nasabah_id
       OR NEW.jumlah IS DISTINCT FROM OLD.jumlah THEN
        RAISE EXCEPTION USING
            ERRCODE = '23514',
            MESSAGE = 'Identitas, pemilik, dan nominal transaksi tidak dapat diubah.';
    END IF;

    IF OLD.status_pembayaran = 'dibayar' THEN
        RAISE EXCEPTION USING
            ERRCODE = '23514',
            MESSAGE = 'Pembayaran yang sudah selesai tidak dapat diubah.';
    END IF;

    IF NEW.status IS DISTINCT FROM OLD.status THEN
        IF OLD.status IS DISTINCT FROM 'menunggu'
           OR NEW.status NOT IN ('disetujui', 'ditolak')
           OR NOT public.is_admin()
           OR NEW.status_pembayaran IS DISTINCT FROM OLD.status_pembayaran
           OR NEW.petugas_pembayar_id IS DISTINCT FROM OLD.petugas_pembayar_id
           OR NEW.dibayar_at IS DISTINCT FROM OLD.dibayar_at THEN
            RAISE EXCEPTION USING
                ERRCODE = '42501',
                MESSAGE = 'Hanya admin yang dapat memutuskan penarikan yang menunggu.';
        END IF;

        RETURN NEW;
    END IF;

    IF NEW.status_pembayaran IS DISTINCT FROM OLD.status_pembayaran THEN
        IF OLD.status_pembayaran IS DISTINCT FROM 'menunggu'
           OR NEW.status_pembayaran IS DISTINCT FROM 'dibayar'
           OR NEW.status IS DISTINCT FROM 'disetujui'
           OR NOT public.is_petugas()
           OR NEW.petugas_pembayar_id IS DISTINCT FROM v_user_id
           OR NEW.dibayar_at IS NULL THEN
            RAISE EXCEPTION USING
                ERRCODE = '42501',
                MESSAGE = 'Hanya petugas yang dapat mengonfirmasi pembayaran yang disetujui.';
        END IF;

        RETURN NEW;
    END IF;

    IF NEW.petugas_pembayar_id IS DISTINCT FROM OLD.petugas_pembayar_id
       OR NEW.dibayar_at IS DISTINCT FROM OLD.dibayar_at THEN
        RAISE EXCEPTION USING
            ERRCODE = '23514',
            MESSAGE = 'Informasi pembayaran tidak dapat diubah secara langsung.';
    END IF;

    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.ubah_status_penarikan (
  p_penarikan_id bigint,
  p_status text
)
  RETURNS public.penarikan
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
DECLARE
    v_user_id uuid := (SELECT auth.uid());
    v_penarikan public.penarikan;
BEGIN
    IF v_user_id IS NULL OR NOT public.is_admin() THEN
        RAISE EXCEPTION USING
            ERRCODE = '42501',
            MESSAGE = 'Hanya admin yang dapat memutuskan penarikan.';
    END IF;

    IF p_penarikan_id IS NULL
       OR p_status IS NULL
       OR p_status NOT IN ('disetujui', 'ditolak') THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE = 'ID atau status penarikan tidak valid.';
    END IF;

    SELECT *
    INTO v_penarikan
    FROM public.penarikan
    WHERE id = p_penarikan_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0002',
            MESSAGE = 'Transaksi penarikan tidak ditemukan.';
    END IF;

    IF v_penarikan.status IS DISTINCT FROM 'menunggu'
       OR v_penarikan.status_pembayaran IS DISTINCT FROM 'menunggu' THEN
        RAISE EXCEPTION USING
            ERRCODE = '23514',
            MESSAGE = 'Hanya penarikan yang masih menunggu dapat diputuskan.';
    END IF;

    UPDATE public.penarikan
    SET status = p_status
    WHERE id = p_penarikan_id
    RETURNING * INTO v_penarikan;

    INSERT INTO public.audit_log (user_id, aktivitas)
    VALUES (
        v_user_id,
        format('Status penarikan #%s diubah menjadi %s.', p_penarikan_id, p_status)
    );

    RETURN v_penarikan;
END;
$function$;

REVOKE ALL ON FUNCTION public.ubah_status_penarikan(bigint, text)
  FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.ubah_status_penarikan(bigint, text)
  TO authenticated;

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

    RETURN v_saldo;
END;
$function$;

REVOKE ALL ON FUNCTION public.saldo_tersedia()
  FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.saldo_tersedia()
  TO authenticated;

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

REVOKE ALL ON FUNCTION public.rekap_saldo_nasabah()
  FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.rekap_saldo_nasabah()
  TO authenticated;

COMMIT;
