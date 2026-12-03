-- =====================================================================
-- YummyCloud AI — chat + lead qualification schema
--
-- No end-user authentication: prospects are identified by phone number.
-- Only the backend touches these tables, using the Supabase SECRET key
-- (bypasses RLS). RLS is enabled with NO policies, so the publishable
-- key / anonymous clients can read or write nothing.
--
-- Flow:
--   prospect (contacts.phone_number)  <-->  business number (agent_numbers.phone_number)
--   conversation.mode = 'ai'    → the AI agent replies
--   conversation.mode = 'human' → a human agent replies, the AI stays silent
--   takeover_conversation() / release_conversation() switch modes atomically
--   and write a 'system' message, so the AI sees where the human took over
--   and handed back when it reads the transcript.
-- =====================================================================

-- ---------- Types ----------------------------------------------------

create type public.conversation_mode   as enum ('ai', 'human');
create type public.conversation_status as enum ('open', 'closed');
create type public.message_sender      as enum ('user', 'ai', 'human_agent', 'system');
create type public.message_status      as enum ('received', 'queued', 'sent', 'delivered', 'read', 'failed');
create type public.handoff_event_type  as enum ('takeover', 'release');
create type public.lead_status         as enum ('in_progress', 'qualified', 'not_interested', 'disqualified');
create type public.answer_source       as enum ('ai', 'human_agent');

-- ---------- Helpers --------------------------------------------------

create or replace function public.set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

-- ---------- agent_numbers: our business (WhatsApp) numbers ----------

create table public.agent_numbers (
  id                       uuid primary key default gen_random_uuid(),
  phone_number             text not null unique check (phone_number ~ '^\+[1-9][0-9]{7,14}$'), -- E.164
  display_name             text not null,
  whatsapp_phone_number_id text unique,          -- Meta's phone number id, filled when WhatsApp is connected
  is_active                boolean not null default true,
  created_at               timestamptz not null default now(),
  updated_at               timestamptz not null default now()
);

-- ---------- human_agents: franchise team members who can take over --

create table public.human_agents (
  id           uuid primary key default gen_random_uuid(),
  name         text not null,
  email        text unique,
  phone_number text check (phone_number is null or phone_number ~ '^\+[1-9][0-9]{7,14}$'),
  is_active    boolean not null default true,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);

-- ---------- contacts: prospects, identified by phone number ---------

create table public.contacts (
  id           uuid primary key default gen_random_uuid(),
  phone_number text not null unique check (phone_number ~ '^\+[1-9][0-9]{7,14}$'), -- E.164, e.g. +919876543210
  name         text,
  language     text check (language in ('english', 'hinglish')),
  opted_out    boolean not null default false,   -- prospect asked us to stop messaging
  opted_out_at timestamptz,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);

-- ---------- conversations: one thread per contact + business number --

create table public.conversations (
  id                      uuid primary key default gen_random_uuid(),
  contact_id              uuid not null references public.contacts(id) on delete cascade,
  agent_number_id         uuid not null references public.agent_numbers(id) on delete restrict,
  status                  public.conversation_status not null default 'open',
  mode                    public.conversation_mode   not null default 'ai',
  assigned_human_agent_id uuid references public.human_agents(id) on delete set null,
  human_since             timestamptz,           -- when the current human takeover started
  last_message_at         timestamptz,
  closed_at               timestamptz,
  created_at              timestamptz not null default now(),
  updated_at              timestamptz not null default now(),
  -- a human-mode conversation always has an assigned human; an AI-mode one never does
  constraint conversations_mode_assignment check (
    (mode = 'human' and assigned_human_agent_id is not null and human_since is not null)
    or (mode = 'ai' and assigned_human_agent_id is null and human_since is null)
  )
);

-- Only one OPEN conversation per prospect per business number.
create unique index conversations_one_open_per_pair
  on public.conversations (contact_id, agent_number_id)
  where status = 'open';

create index conversations_inbox_idx on public.conversations (status, mode, last_message_at desc);

-- ---------- messages: the full transcript (user, AI, human, system) --

create table public.messages (
  id                 uuid primary key default gen_random_uuid(),
  conversation_id    uuid not null references public.conversations(id) on delete cascade,
  sender             public.message_sender not null,
  human_agent_id     uuid references public.human_agents(id) on delete set null,
  content            text not null,
  status             public.message_status not null default 'received',
  whatsapp_message_id text unique,               -- dedupes WhatsApp webhook retries
  metadata           jsonb not null default '{}'::jsonb,
  created_at         timestamptz not null default now(),
  constraint messages_human_sender check (
    (sender = 'human_agent' and human_agent_id is not null)
    or (sender <> 'human_agent' and human_agent_id is null)
  )
);

create index messages_conversation_time_idx on public.messages (conversation_id, created_at);

-- Keep conversations.last_message_at current for the inbox.
create or replace function public.touch_conversation_last_message()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  update public.conversations
     set last_message_at = new.created_at
   where id = new.conversation_id
     and (last_message_at is null or last_message_at < new.created_at);
  return new;
end;
$$;

create trigger messages_touch_conversation
  after insert on public.messages
  for each row execute function public.touch_conversation_last_message();

-- ---------- handoff_events: audit trail of human takeovers -----------

create table public.handoff_events (
  id              uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  event           public.handoff_event_type not null,
  human_agent_id  uuid not null references public.human_agents(id) on delete restrict,
  note            text,   -- release: what the human covered / agreed, for the AI to pick up from
  created_at      timestamptz not null default now()
);

create index handoff_events_conversation_idx on public.handoff_events (conversation_id, created_at);

-- ---------- leads: qualification answers (one per prospect) ----------
-- Answers are stored as short codes; the app maps codes <-> display labels.

create table public.leads (
  id                uuid primary key default gen_random_uuid(),
  contact_id        uuid not null unique references public.contacts(id) on delete cascade,
  status            public.lead_status not null default 'in_progress',

  -- Q1 location (free text)
  location_city     text,
  location_state    text,
  location_locality text,
  -- Q2 – Q10
  budget            text check (budget in ('3_5_lakh', '5_15_lakh', '15_25_lakh', '25_50_lakh', '50_lakh_1_crore', 'above_1_crore')),
  franchise_type    text check (franchise_type in ('single_brand', 'multi_brand_food_court', 'cloud_kitchen', 'cafe_qsr', 'master_franchise', 'not_sure')),
  property_status   text check (property_status in ('own', 'rented', 'searching', 'need_assistance')),
  space_size        text check (space_size in ('below_300', '300_600', '600_1000', '1000_2000', 'above_2000', 'not_finalized')),
  experience        text check (experience in ('current_food_business', 'previous_experience', 'other_business', 'first_time')),
  operating_model   text check (operating_model in ('fofo', 'foco', 'fosm', 'fico', 'need_help')),
  timeline          text check (timeline in ('within_30_days', '1_3_months', '3_6_months', '6_12_months', 'exploring')),
  expansion         text check (expansion in ('one_outlet', '2_3_outlets', '4_5_outlets', '5_plus_outlets', 'master_rights')),
  next_step         text check (next_step in ('brochure', 'investment_details', 'callback', 'online_meeting', 'site_visit', 'agreement')),

  declined_questions text[] not null default '{}', -- questions the prospect chose not to answer (don't ask again)
  last_updated_by   public.answer_source,
  qualified_at      timestamptz,
  salesforce_lead_id text unique,                -- set when synced to Salesforce
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now()
);

create index leads_status_idx on public.leads (status);

-- ---------- updated_at triggers -------------------------------------

create trigger agent_numbers_updated_at before update on public.agent_numbers for each row execute function public.set_updated_at();
create trigger human_agents_updated_at  before update on public.human_agents  for each row execute function public.set_updated_at();
create trigger contacts_updated_at      before update on public.contacts      for each row execute function public.set_updated_at();
create trigger conversations_updated_at before update on public.conversations for each row execute function public.set_updated_at();
create trigger leads_updated_at         before update on public.leads         for each row execute function public.set_updated_at();

-- ---------- Handoff functions (atomic mode switches) -----------------

-- A human agent takes over: the AI stops replying.
create or replace function public.takeover_conversation(
  p_conversation_id uuid,
  p_human_agent_id  uuid,
  p_reason          text default null
)
returns public.conversations
language plpgsql
set search_path = ''
as $$
declare
  v_conv  public.conversations;
  v_agent public.human_agents;
begin
  select * into v_agent from public.human_agents where id = p_human_agent_id and is_active;
  if not found then
    raise exception 'Human agent % not found or inactive', p_human_agent_id using errcode = 'P0002';
  end if;

  select * into v_conv from public.conversations where id = p_conversation_id for update;
  if not found then
    raise exception 'Conversation % not found', p_conversation_id using errcode = 'P0002';
  end if;
  if v_conv.status <> 'open' then
    raise exception 'Conversation % is closed', p_conversation_id using errcode = '22023';
  end if;
  if v_conv.mode = 'human' then
    if v_conv.assigned_human_agent_id = p_human_agent_id then
      return v_conv; -- already ours: no-op
    end if;
    raise exception 'Conversation % is already handled by another human agent', p_conversation_id using errcode = '55P03';
  end if;

  update public.conversations
     set mode = 'human', assigned_human_agent_id = p_human_agent_id, human_since = now()
   where id = p_conversation_id
  returning * into v_conv;

  insert into public.handoff_events (conversation_id, event, human_agent_id, note)
  values (p_conversation_id, 'takeover', p_human_agent_id, p_reason);

  insert into public.messages (conversation_id, sender, content, status)
  values (p_conversation_id, 'system',
          format('Human agent %s took over the chat.%s', v_agent.name,
                 coalesce(' Reason: ' || p_reason, '')),
          'sent');

  return v_conv;
end;
$$;

-- The human hands back to the AI. The note tells the AI what was covered.
create or replace function public.release_conversation(
  p_conversation_id uuid,
  p_human_agent_id  uuid,
  p_note            text default null
)
returns public.conversations
language plpgsql
set search_path = ''
as $$
declare
  v_conv  public.conversations;
  v_agent public.human_agents;
begin
  select * into v_conv from public.conversations where id = p_conversation_id for update;
  if not found then
    raise exception 'Conversation % not found', p_conversation_id using errcode = 'P0002';
  end if;
  if v_conv.mode = 'ai' then
    return v_conv; -- already with the AI: no-op
  end if;
  if v_conv.assigned_human_agent_id <> p_human_agent_id then
    raise exception 'Conversation % is handled by another human agent', p_conversation_id using errcode = '55P03';
  end if;

  select * into v_agent from public.human_agents where id = p_human_agent_id;

  update public.conversations
     set mode = 'ai', assigned_human_agent_id = null, human_since = null
   where id = p_conversation_id
  returning * into v_conv;

  insert into public.handoff_events (conversation_id, event, human_agent_id, note)
  values (p_conversation_id, 'release', p_human_agent_id, p_note);

  insert into public.messages (conversation_id, sender, content, status)
  values (p_conversation_id, 'system',
          format('Human agent %s handed the chat back to the AI assistant.%s', v_agent.name,
                 coalesce(' Note from the human agent: ' || p_note, '')),
          'sent');

  return v_conv;
end;
$$;

-- ---------- Security -------------------------------------------------
-- RLS on, no policies: only the secret key (service_role, bypasses RLS) can access.

alter table public.agent_numbers  enable row level security;
alter table public.human_agents   enable row level security;
alter table public.contacts       enable row level security;
alter table public.conversations  enable row level security;
alter table public.messages       enable row level security;
alter table public.handoff_events enable row level security;
alter table public.leads          enable row level security;

-- Functions are executable by PUBLIC by default — restrict them to the backend.
revoke execute on function public.takeover_conversation(uuid, uuid, text) from public, anon, authenticated;
revoke execute on function public.release_conversation(uuid, uuid, text)  from public, anon, authenticated;
grant  execute on function public.takeover_conversation(uuid, uuid, text) to service_role;
grant  execute on function public.release_conversation(uuid, uuid, text)  to service_role;
