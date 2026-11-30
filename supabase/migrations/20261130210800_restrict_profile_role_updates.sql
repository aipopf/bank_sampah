BEGIN;

REVOKE UPDATE ON TABLE public.profiles
  FROM PUBLIC, anon, authenticated;
REVOKE UPDATE (id, nama, email, nomor_telepon, alamat, role, created_at, saldo)
  ON TABLE public.profiles
  FROM PUBLIC, anon, authenticated;
GRANT UPDATE (nama, email, nomor_telepon, alamat)
  ON TABLE public.profiles
  TO authenticated;

CREATE OR REPLACE FUNCTION public.ubah_role_pengguna (
  p_user_id uuid,
  p_role text
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
DECLARE
    v_admin_id uuid := (SELECT auth.uid());
    v_current_role text;
BEGIN
    IF v_admin_id IS NULL OR NOT public.is_admin() THEN
        RAISE EXCEPTION USING
            ERRCODE = '42501',
            MESSAGE = 'Hanya admin yang dapat mengubah role pengguna.';
    END IF;

    IF p_user_id IS NULL
       OR p_role IS NULL
       OR p_role NOT IN ('admin', 'petugas', 'nasabah') THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE = 'ID pengguna atau role tidak valid.';
    END IF;

    IF p_user_id = v_admin_id THEN
        RAISE EXCEPTION USING
            ERRCODE = '42501',
            MESSAGE = 'Admin tidak dapat mengubah role miliknya sendiri.';
    END IF;

    SELECT profile.role
    INTO v_current_role
    FROM public.profiles AS profile
    WHERE profile.id = p_user_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION USING
            ERRCODE = 'P0002',
            MESSAGE = 'Profil pengguna tidak ditemukan.';
    END IF;

    IF v_current_role IS NOT DISTINCT FROM p_role THEN
        RETURN;
    END IF;

    UPDATE public.profiles
    SET role = p_role
    WHERE id = p_user_id;

    INSERT INTO public.audit_log (user_id, aktivitas)
    VALUES (
        v_admin_id,
        format('Role profil %s diubah menjadi %s.', p_user_id, p_role)
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.ubah_role_pengguna(uuid, text)
  FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.ubah_role_pengguna(uuid, text)
  TO authenticated;

COMMIT;
