-- TikaGram / Supabase schema
-- Run this file in Supabase SQL Editor. Never put service_role keys in the website.

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  username text not null unique check (username ~ '^[a-z0-9_]{3,20}$'),
  display_name text not null default '',
  avatar_url text,
  bio text not null default '',
  created_at timestamptz not null default now()
);

create table if not exists public.conversations (
  id uuid primary key default gen_random_uuid(),
  is_group boolean not null default false,
  title text,
  created_by uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);

create table if not exists public.conversation_members (
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  joined_at timestamptz not null default now(),
  primary key (conversation_id, user_id)
);

create table if not exists public.messages (
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  sender_id uuid not null references auth.users(id) on delete cascade,
  body jsonb not null,
  created_at timestamptz not null default now()
);

create index if not exists messages_conversation_created_idx
  on public.messages (conversation_id, created_at desc);
create index if not exists conversation_members_user_idx
  on public.conversation_members (user_id, conversation_id);

alter table public.profiles enable row level security;
alter table public.conversations enable row level security;
alter table public.conversation_members enable row level security;
alter table public.messages enable row level security;

-- SECURITY DEFINER helper avoids recursive RLS checks between membership and messages.
create or replace function public.is_conversation_member(target_conversation uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.conversation_members m
    where m.conversation_id = target_conversation and m.user_id = auth.uid()
  );
$$;
revoke all on function public.is_conversation_member(uuid) from public;
grant execute on function public.is_conversation_member(uuid) to authenticated;


drop policy if exists "Profiles are visible to signed-in users" on public.profiles;
create policy "Profiles are visible to signed-in users"
  on public.profiles for select to authenticated using (true);

drop policy if exists "Users create their own profile" on public.profiles;
create policy "Users create their own profile"
  on public.profiles for insert to authenticated with check (id = auth.uid());

drop policy if exists "Users update their own profile" on public.profiles;
create policy "Users update their own profile"
  on public.profiles for update to authenticated
  using (id = auth.uid()) with check (id = auth.uid());

drop policy if exists "Members can view conversations" on public.conversations;
create policy "Members can view conversations"
  on public.conversations for select to authenticated
  using (public.is_conversation_member(id));

drop policy if exists "Authenticated users create conversations" on public.conversations;
create policy "Authenticated users create conversations"
  on public.conversations for insert to authenticated
  with check (created_by = auth.uid());

drop policy if exists "Members can view membership" on public.conversation_members;
create policy "Members can view membership"
  on public.conversation_members for select to authenticated
  using (public.is_conversation_member(conversation_id));

drop policy if exists "Users can join conversations they create" on public.conversation_members;
create policy "Users can join conversations they create"
  on public.conversation_members for insert to authenticated
  with check (
    user_id = auth.uid()
    and exists (
      select 1 from public.conversations c
      where c.id = conversation_id and c.created_by = auth.uid()
    )
  );

drop policy if exists "Members can read messages" on public.messages;
create policy "Members can read messages"
  on public.messages for select to authenticated
  using (public.is_conversation_member(messages.conversation_id));

drop policy if exists "Members can send messages as themselves" on public.messages;
create policy "Members can send messages as themselves"
  on public.messages for insert to authenticated
  with check (
    sender_id = auth.uid()
    and public.is_conversation_member(messages.conversation_id)
  );

drop policy if exists "Senders can delete their own messages" on public.messages;
create policy "Senders can delete their own messages"
  on public.messages for delete to authenticated
  using (sender_id = auth.uid());

-- Enable Realtime for messages (safe to run repeatedly).
do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'messages'
  ) then
    alter publication supabase_realtime add table public.messages;
  end if;
exception when undefined_object then
  raise notice 'supabase_realtime publication is not available yet; enable Realtime for public.messages in Dashboard.';
end $$;


-- Public registration helper: reveals only whether a username is available.
create or replace function public.is_username_available(candidate_username text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select
    lower(trim(candidate_username)) ~ '^[a-z0-9_]{3,20}$'
    and not exists (
      select 1 from public.profiles p
      where p.username = lower(trim(candidate_username))
    );
$$;

revoke all on function public.is_username_available(text) from public;
grant execute on function public.is_username_available(text) to anon, authenticated;

-- Create a private one-to-one conversation by username.
-- Both participants are added atomically; users cannot add arbitrary members
-- to conversations they do not own.
create or replace function public.create_direct_conversation(peer_username text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  me_id uuid := auth.uid();
  peer_id uuid;
  conversation_id uuid;
begin
  if me_id is null then
    raise exception 'Authentication required';
  end if;

  select p.id into peer_id
  from public.profiles p
  where p.username = lower(trim(peer_username));

  if peer_id is null then
    raise exception 'User not found';
  end if;
  if peer_id = me_id then
    raise exception 'Cannot create a conversation with yourself';
  end if;

  -- Serialize creation for this pair and reuse the same conversation for both users.
  perform pg_advisory_xact_lock(hashtext(least(me_id::text, peer_id::text) || ':' || greatest(me_id::text, peer_id::text)));

  select c.id into conversation_id
  from public.conversations c
  where c.is_group = false
    and exists (select 1 from public.conversation_members a where a.conversation_id=c.id and a.user_id=me_id)
    and exists (select 1 from public.conversation_members b where b.conversation_id=c.id and b.user_id=peer_id)
    and (select count(*) from public.conversation_members z where z.conversation_id=c.id)=2
  limit 1;

  if conversation_id is not null then
    return conversation_id;
  end if;

  insert into public.conversations (created_by, is_group)
  values (me_id, false)
  returning id into conversation_id;

  insert into public.conversation_members (conversation_id, user_id)
  values (conversation_id, me_id), (conversation_id, peer_id);

  return conversation_id;
end;
$$;

revoke all on function public.create_direct_conversation(text) from public;
grant execute on function public.create_direct_conversation(text) to authenticated;

-- Explicit API grants; row-level security remains the access boundary.
grant select, insert, update on public.profiles to authenticated;
grant select, insert on public.conversations to authenticated;
grant select, insert on public.conversation_members to authenticated;
grant select, insert, delete on public.messages to authenticated;

-- Telegram-style editing and delete-for-everyone markers.
alter table public.messages add column if not exists edited_at timestamptz;
alter table public.messages add column if not exists deleted_at timestamptz;

drop policy if exists "Senders can edit their own messages" on public.messages;
create policy "Senders can edit their own messages"
  on public.messages for update to authenticated
  using (sender_id = auth.uid())
  with check (sender_id = auth.uid());

grant update on public.messages to authenticated;
