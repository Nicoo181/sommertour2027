-- SommerTours2027: Anmeldeportal für Einkaufsfahrten
-- Einmal komplett im Supabase SQL Editor ausführen. Danach den ersten Admin anlegen:
--   select intern.admin_einrichten('Nico');
-- Der angezeigte Code ist das Admin-Login.
--
-- Alle Tabellen liegen im Schema "intern", das über das Internet nicht erreichbar ist.
-- Die Website darf nur die Funktionen portal_* aufrufen, und die prüfen das Login selbst.
-- Nach der Reise alle Daten löschen:  drop schema intern cascade;

create schema intern;
revoke all on schema intern from public;

create table intern.personen (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(name) between 2 and 80),
  code_hash bytea not null,
  ist_admin boolean not null default false
);
create unique index personen_name on intern.personen (lower(name));

create table intern.sitzungen (
  token_hash bytea primary key,
  person_id uuid not null references intern.personen on delete cascade,
  gueltig_bis timestamptz not null default now() + interval '30 days'
);

create table intern.fahrten (
  id uuid primary key default gen_random_uuid(),
  titel text not null check (length(titel) between 2 and 100),
  abfahrt timestamptz not null,
  anmeldeschluss timestamptz not null,
  treffpunkt text not null default '' check (length(treffpunkt) <= 200),
  plaetze int not null check (plaetze between 1 and 100),
  check (anmeldeschluss <= abfahrt)
);

create table intern.anmeldungen (
  fahrt_id uuid not null references intern.fahrten on delete cascade,
  person_id uuid not null references intern.personen on delete cascade,
  angemeldet_am timestamptz not null default now(),
  primary key (fahrt_id, person_id)
);

-- ---------- interne Helfer ----------

create function intern.hash(t text) returns bytea
language sql immutable set search_path = '' as
$$ select sha256(convert_to(t, 'UTF8')) $$;

create function intern.code_hash(c text) returns bytea
language sql immutable set search_path = '' as
$$ select intern.hash(regexp_replace(upper(coalesce(c, '')), '[^A-Z0-9]', '', 'g')) $$;

-- 8 Zeichen, ohne die verwechselbaren 0/O und 1/I
create function intern.neuer_code() returns text
language sql volatile set search_path = '' as $$
  select string_agg(substr('ABCDEFGHJKLMNPQRSTUVWXYZ23456789', get_byte(b, i) % 32 + 1, 1)
                    || case when i = 3 then '-' else '' end, '' order by i)
  from (select sha256(uuid_send(gen_random_uuid())) as b) z, generate_series(0, 7) i
$$;

create function intern.zeit(t timestamptz) returns text
language sql stable set search_path = '' as
$$ select to_char(t at time zone 'Europe/Berlin', 'YYYY-MM-DD"T"HH24:MI') $$;

create function intern.wer(p_token text, p_admin boolean default false) returns intern.personen
language plpgsql stable set search_path = '' as $$
declare p intern.personen;
begin
  select x.* into p from intern.personen x
    join intern.sitzungen s on s.person_id = x.id
   where s.token_hash = intern.hash(p_token) and s.gueltig_bis > now();
  if p.id is null then
    raise exception 'Bitte neu anmelden.' using errcode = 'PT401';
  end if;
  if p_admin and not p.ist_admin then
    raise exception 'Nur für Admins.' using errcode = 'PT403';
  end if;
  return p;
end $$;

create function intern.admin_einrichten(p_name text) returns text
language plpgsql set search_path = '' as $$
declare c text := intern.neuer_code();
begin
  insert into intern.personen (name, code_hash, ist_admin)
  values (trim(p_name), intern.code_hash(c), true);
  return c;
end $$;

-- ---------- für die Website ----------

create function public.portal_login(p_name text, p_code text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare p intern.personen; t text;
begin
  select * into p from intern.personen
   where lower(name) = lower(trim(p_name)) and code_hash = intern.code_hash(p_code);
  if p.id is null then
    raise exception 'Name oder Code stimmt nicht.';
  end if;
  t := gen_random_uuid()::text || gen_random_uuid()::text;
  delete from intern.sitzungen where gueltig_bis < now();
  insert into intern.sitzungen (token_hash, person_id) values (intern.hash(t), p.id);
  return jsonb_build_object('token', t);
end $$;

create function public.portal_logout(p_token text) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  delete from intern.sitzungen where token_hash = intern.hash(p_token);
  return '{}';
end $$;

-- Jugendliche sehen nur Platzzahlen, Namen bekommt ausschließlich der Admin.
create function public.portal_uebersicht(p_token text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare p intern.personen := intern.wer(p_token); f jsonb; l jsonb;
begin
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', x.id, 'titel', x.titel, 'treffpunkt', x.treffpunkt, 'plaetze', x.plaetze,
      'abfahrt', intern.zeit(x.abfahrt), 'anmeldeschluss', intern.zeit(x.anmeldeschluss),
      'offen', x.anmeldeschluss > now(), 'vorbei', x.abfahrt < now(),
      'belegt', (select count(*) from intern.anmeldungen a where a.fahrt_id = x.id),
      'dabei', exists (select 1 from intern.anmeldungen a where a.fahrt_id = x.id and a.person_id = p.id)
    ) || case when p.ist_admin then jsonb_build_object('teilnehmer', (
      select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'name', q.name) order by a.angemeldet_am), '[]')
        from intern.anmeldungen a join intern.personen q on q.id = a.person_id
       where a.fahrt_id = x.id)) else '{}' end
    order by x.abfahrt), '[]') into f
  from intern.fahrten x
  where p.ist_admin or x.abfahrt > now();

  if p.ist_admin then
    select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'name', q.name,
      'fahrten', (select count(*) from intern.anmeldungen a where a.person_id = q.id)) order by lower(q.name)), '[]')
      into l from intern.personen q where not q.ist_admin;
  end if;
  return jsonb_build_object('name', p.name, 'admin', p.ist_admin, 'fahrten', f, 'personen', l);
end $$;

create function public.portal_anmelden(p_token text, p_fahrt uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare p intern.personen := intern.wer(p_token); f intern.fahrten;
begin
  if p.ist_admin then raise exception 'Admins belegen keine Plätze.'; end if;
  -- Zeilensperre: gleichzeitige Anmeldungen laufen nacheinander, nie über das Limit
  select * into f from intern.fahrten where id = p_fahrt for update;
  if f.id is null then raise exception 'Diese Fahrt gibt es nicht mehr.'; end if;
  if f.anmeldeschluss <= now() then raise exception 'Die Anmeldung ist geschlossen.'; end if;
  if exists (select 1 from intern.anmeldungen where fahrt_id = f.id and person_id = p.id) then
    return '{}';
  end if;
  if (select count(*) from intern.anmeldungen where fahrt_id = f.id) >= f.plaetze then
    raise exception 'Leider sind schon alle Plätze belegt.';
  end if;
  insert into intern.anmeldungen (fahrt_id, person_id) values (f.id, p.id);
  return '{}';
end $$;

create function public.portal_abmelden(p_token text, p_fahrt uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare p intern.personen := intern.wer(p_token);
begin
  if exists (select 1 from intern.fahrten where id = p_fahrt and anmeldeschluss <= now()) then
    raise exception 'Der Anmeldeschluss ist vorbei. Bitte sag dem Team Bescheid.';
  end if;
  delete from intern.anmeldungen where fahrt_id = p_fahrt and person_id = p.id;
  return '{}';
end $$;

create function public.portal_admin_fahrt_speichern(
  p_token text, p_id uuid, p_titel text, p_abfahrt timestamp, p_anmeldeschluss timestamp,
  p_treffpunkt text, p_plaetze int) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare ab timestamptz := p_abfahrt at time zone 'Europe/Berlin';
        schluss timestamptz := p_anmeldeschluss at time zone 'Europe/Berlin';
begin
  perform intern.wer(p_token, true);
  if schluss > ab then raise exception 'Der Anmeldeschluss muss vor der Abfahrt liegen.'; end if;
  if p_id is null then
    insert into intern.fahrten (titel, abfahrt, anmeldeschluss, treffpunkt, plaetze)
    values (trim(p_titel), ab, schluss, trim(p_treffpunkt), p_plaetze);
  else
    perform 1 from intern.fahrten where id = p_id for update;
    if not found then raise exception 'Diese Fahrt gibt es nicht mehr.'; end if;
    if (select count(*) from intern.anmeldungen where fahrt_id = p_id) > p_plaetze then
      raise exception 'Es sind schon mehr Jugendliche angemeldet. Bitte zuerst jemanden austragen.';
    end if;
    update intern.fahrten set titel = trim(p_titel), abfahrt = ab, anmeldeschluss = schluss,
      treffpunkt = trim(p_treffpunkt), plaetze = p_plaetze where id = p_id;
  end if;
  return '{}';
end $$;

create function public.portal_admin_fahrt_loeschen(p_token text, p_id uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform intern.wer(p_token, true);
  delete from intern.fahrten where id = p_id;
  return '{}';
end $$;

create function public.portal_admin_austragen(p_token text, p_fahrt uuid, p_person uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform intern.wer(p_token, true);
  delete from intern.anmeldungen where fahrt_id = p_fahrt and person_id = p_person;
  return '{}';
end $$;

-- Codes werden nur verschlüsselt gespeichert und deshalb genau einmal zurückgegeben.
create function public.portal_admin_personen_anlegen(p_token text, p_namen text[]) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare n text; c text; r jsonb := '[]';
begin
  perform intern.wer(p_token, true);
  foreach n in array p_namen loop
    n := trim(n);
    continue when n = '';
    if length(n) not between 2 and 80 then
      raise exception 'Ungültiger Name: %', left(n, 80);
    end if;
    if exists (select 1 from intern.personen where lower(name) = lower(n)) then
      raise exception '"%" gibt es schon. Bitte z. B. den Nachnamen ergänzen. Es wurde noch niemand angelegt.', n;
    end if;
    c := intern.neuer_code();
    insert into intern.personen (name, code_hash) values (n, intern.code_hash(c));
    r := r || jsonb_build_object('name', n, 'code', c);
  end loop;
  return r;
end $$;

create function public.portal_admin_neuer_code(p_token text, p_person uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare c text := intern.neuer_code(); n text;
begin
  perform intern.wer(p_token, true);
  update intern.personen set code_hash = intern.code_hash(c)
   where id = p_person and not ist_admin returning name into n;
  if n is null then raise exception 'Person nicht gefunden.'; end if;
  delete from intern.sitzungen where person_id = p_person;
  return jsonb_build_array(jsonb_build_object('name', n, 'code', c));
end $$;

create function public.portal_admin_person_loeschen(p_token text, p_person uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform intern.wer(p_token, true);
  delete from intern.personen where id = p_person and not ist_admin;
  return '{}';
end $$;

-- ---------- Rechte ----------
revoke all on all tables in schema intern from public, anon, authenticated;
revoke all on all functions in schema intern from public, anon, authenticated;

do $$
declare f regprocedure;
begin
  for f in select p.oid::regprocedure from pg_proc p
            where p.pronamespace = 'public'::regnamespace and p.proname like 'portal\_%' loop
    execute format('revoke all on function %s from public, authenticated', f);
    execute format('grant execute on function %s to anon', f);
  end loop;
end $$;

notify pgrst, 'reload schema';
