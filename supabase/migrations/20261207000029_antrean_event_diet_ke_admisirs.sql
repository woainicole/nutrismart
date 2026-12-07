-- ============================================================
-- Migration 29: antrean event diet NutriSmart -> AdmisiRS (tanpa ekstensi)
--
-- Latar belakang:
--   Firestore AdmisiRS mewajibkan login, jadi NutriSmart tidak bisa menulis
--   ke sana lewat REST tanpa token. Sebagai gantinya, AdmisiRS (yang sudah
--   login) menarik event diet yang berstatus 'menunggu' dari sini, menerapkannya
--   ke Firestore sendiri, lalu menandainya lewat RPC di bawah.
--
-- Cakupan sengaja sempit: hanya event diet.diperbarui dari nutrismart.
-- Idempotent: aman dijalankan ulang.
-- ============================================================

create or replace function public.ambil_event_keluar(p_limit int default 20)
returns jsonb
language sql
security definer
set search_path = public
stable
as $$
  select coalesce(jsonb_agg(payload order by created_at), '[]'::jsonb)
  from (
    select payload, created_at
    from integrasi_log
    where arah   = 'keluar'
      and sumber = 'nutrismart'
      and jenis  = 'diet.diperbarui'
      and status = 'menunggu'
    order by created_at
    limit greatest(1, least(coalesce(p_limit, 20), 50))
  ) t;
$$;

create or replace function public.tandai_event_keluar(
  p_event_id text,
  p_ok       boolean,
  p_pesan    text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
begin
  update integrasi_log
     set status = case when p_ok then 'diterima' else 'gagal' end,
         pesan  = left(coalesce(p_pesan,
                    case when p_ok then 'Diterapkan di AdmisiRS.' else 'Ditolak AdmisiRS.' end), 500)
   where event_id = p_event_id
     and arah     = 'keluar'
     and sumber   = 'nutrismart'
     and jenis    = 'diet.diperbarui'
     and status   = 'menunggu';

  return jsonb_build_object('ok', found);
end;
$$;

grant execute on function public.ambil_event_keluar(int) to anon, authenticated;
grant execute on function public.tandai_event_keluar(text, boolean, text) to anon, authenticated;

comment on function public.ambil_event_keluar(int) is
  'Daftar payload event diet.diperbarui (status menunggu) untuk ditarik AdmisiRS.';
comment on function public.tandai_event_keluar(text, boolean, text) is
  'AdmisiRS menandai event diet sebagai diterima/gagal setelah diterapkan.';

-- Perbarui pesan log agar tidak menyebut ekstensi
create or replace function public.emit_diet_diperbarui(
  p_no_rm      text,
  p_jenis_diet text,
  p_berlaku    date default current_date
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_event_id text := gen_random_uuid()::text;
  v_envelope jsonb;
  v_waktu    text;
begin
  v_waktu := to_char(now() at time zone 'Asia/Jakarta', 'YYYY-MM-DD"T"HH24:MI:SS+07:00');

  v_envelope := jsonb_build_object(
    'versi',   1,
    'eventId', v_event_id,
    'jenis',   'diet.diperbarui',
    'sumber',  'nutrismart',
    'waktu',   v_waktu,
    'data',    jsonb_build_object(
      'noRm',         p_no_rm,
      'jenisDiet',    p_jenis_diet,
      'berlakuSejak', p_berlaku::text
    )
  );

  insert into integrasi_log (event_id, jenis, sumber, arah, status, no_rm, pesan, payload)
  values (v_event_id, 'diet.diperbarui', 'nutrismart', 'keluar', 'menunggu',
          p_no_rm, 'Menunggu diterapkan AdmisiRS (otomatis saat AdmisiRS terbuka).', v_envelope)
  on conflict (event_id) do nothing;

  return v_envelope;
end;
$$;

grant execute on function public.emit_diet_diperbarui(text, text, date) to authenticated;
