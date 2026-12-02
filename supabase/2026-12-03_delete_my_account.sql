-- 한자 노트 · 회원 탈퇴 (v47, 2026-12-03)
-- Supabase 대시보드 > SQL Editor 에 붙여넣고 Run (한 번만). 여러 번 실행해도 안전.
--
-- 앱의 탈퇴 순서: ① 비밀번호 재확인 → ② 본인 신고 첨부 사진 삭제(Storage) → ③ delete_my_account() → ④ 기기 데이터 삭제
-- ③은 함수 하나 = 트랜잭션 하나라서, 중간에 실패하면 전부 취소된다(반쯤 지워진 상태 없음).
-- service_role 키는 쓰지 않는다(CLAUDE.md 규칙 1).

-- 1) 본인 폴더(<user_id>/...)의 신고 첨부 사진을 본인이 지울 수 있게 (관리자 삭제 정책은 그대로)
drop policy if exists reports_img_delete_own on storage.objects;
create policy reports_img_delete_own on storage.objects for delete to authenticated
  using (bucket_id = 'reports' and (storage.foldername(name))[1] = auth.uid()::text);

-- 2) 내 계정과 모든 기록 삭제
--    public 스키마에서 user_id 열이 있는 모든 테이블의 내 행을 지운다.
--    → 나중에 user_id 열을 가진 테이블이 새로 생겨도 자동으로 함께 지워진다.
--    user_id 가 아닌 다른 이름으로 사용자를 가리키는 테이블을 만들면 이 함수도 고쳐야 한다.
create or replace function public.delete_my_account()
returns void language plpgsql security definer set search_path = public as $$
declare
  v_uid uuid := auth.uid();
  r record;
begin
  if v_uid is null then raise exception 'NOT_LOGGED_IN'; end if;

  -- 관리자 계정은 앱에서 탈퇴 불가: 관리자가 사라지면 "첫 가입자 = 관리자" 규칙 때문에
  -- 다음 가입자가 관리자가 될 수 있다(전체 사용자 기록 열람 권한).
  if exists (select 1 from public.profiles where id = v_uid and role = 'admin') then
    raise exception 'ADMIN_CANNOT_DELETE';
  end if;

  -- 첨부 사진이 남아 있으면 중단(앱이 ②를 먼저 끝냈어야 함). 서버 기록은 하나도 안 지워진 상태로 끝난다.
  if exists (select 1 from storage.objects
             where bucket_id = 'reports' and (storage.foldername(name))[1] = v_uid::text) then
    raise exception 'FILES_REMAIN';
  end if;

  for r in
    select c.table_name
    from information_schema.columns c
    join information_schema.tables t
      on t.table_schema = c.table_schema and t.table_name = c.table_name
    where c.table_schema = 'public' and c.column_name = 'user_id' and t.table_type = 'BASE TABLE'
  loop
    execute format('delete from public.%I where user_id = $1', r.table_name) using v_uid;
  end loop;

  delete from public.profiles where id = v_uid;
  delete from auth.users where id = v_uid;   -- 로그인 정보(이메일·비밀번호)·세션까지 삭제
end $$;

revoke all on function public.delete_my_account() from public;
grant execute on function public.delete_my_account() to authenticated;

-- (확인용) 탈퇴 후 남은 행이 없는지: 아래에 탈퇴한 사용자의 id 를 넣고 실행
-- select 'auth.users', count(*) from auth.users where id = '<uid>'
-- union all select 'profiles', count(*) from public.profiles where id = '<uid>'
-- union all select 'storage', count(*) from storage.objects where bucket_id='reports' and name like '<uid>/%';
