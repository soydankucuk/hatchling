-- Item 10 / E1: search_path pinned, anon runs nothing, internals hidden
begin;
create extension if not exists pgtap with schema extensions;
select plan(8);

create temp view pub_funcs as
  select p.oid, p.proname, p.prosecdef, p.proconfig, p.proacl
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public'
    and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e');

select is((select count(*)::int from pub_funcs
           where prosecdef and not coalesce(proconfig, '{}') @> array['search_path=public, pg_temp']),
          0, 'every public SECURITY DEFINER function pins search_path = public, pg_temp');

select is((select count(*)::int from pub_funcs where has_function_privilege('anon', oid, 'EXECUTE')),
          0, 'anon can execute no public function');

select is((select count(*)::int from pub_funcs
           where proacl is null
              or exists (select 1 from aclexplode(proacl) a where a.grantee = 0 and a.privilege_type = 'EXECUTE')),
          0, 'PUBLIC can execute no public function');

select ok(has_function_privilege('authenticated', 'public.is_couple_member(uuid)', 'EXECUTE'),
          'authenticated may call is_couple_member');
select ok(has_function_privilege('authenticated', 'public.can_view_since(uuid, timestamptz)', 'EXECUTE'),
          'authenticated may call can_view_since');
select ok(has_function_privilege('authenticated', 'public.shares_couple_with(uuid)', 'EXECUTE'),
          'authenticated may call shares_couple_with');

select is((select count(*)::int from pub_funcs
           where proname in ('handle_new_user', 'game_rules', 'local_day', 'day_window')
             and has_function_privilege('authenticated', oid, 'EXECUTE')),
          0, 'internal functions are not executable by authenticated');

-- a function created later gets no default rights
create function public.zz_probe() returns int language sql as 'select 1';
select is((select count(*)::int from pg_proc where proname = 'zz_probe'
             and (has_function_privilege('anon', oid, 'EXECUTE')
               or has_function_privilege('authenticated', oid, 'EXECUTE'))),
          0, 'new functions are closed by default');

select * from finish();
rollback;
