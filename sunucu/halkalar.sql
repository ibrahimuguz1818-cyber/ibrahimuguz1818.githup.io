-- =====================================================================================
-- Darülfünun Suffesi — HALKALAR altyapısı
-- Supabase → SQL Editor'e bu dosyanın tamamını yapıştırıp bir kez "Run" de.
-- Tekrar çalıştırmak zararsızdır (her adım "yoksa oluştur / varsa değiştir" biçimindedir).
--
-- Ne yapar:
--  1) Yeni tablolar: halkalar, halka_uyeler, halka_kitaplar, halka_davet (davet kodları), kisisel_raf.
--     kayitlar tablosuna "halka" sütunu eklenir (boş = yalnız sahibine özel kayıt).
--  2) İlk çalıştırmada bugünkü her şey "Darülfünun Halkası"na taşınır: bütün üyeler, bütün kitaplar,
--     bütün vurgu/not/hâşiyeler. Bugünkü kullanıcılar bir fark görmez.
--  3) Gizlilik kuralları (RLS): herkes yalnız üyesi olduğu halkaların kitaplarını, notlarını ve üyelerini görür.
--     "Yalnız bana" kayıtlarını yalnız sahibi görür. Kurucu bütün halkaları ve halka notlarını görür
--     (kişilerin özel notlarını görmez). Eski kurallar silinmez; üzerine KISITLAYICI kurallar eklenir.
--  4) Halka işlemleri için fonksiyonlar (RPC): halka kur, koda katıl, kodu yenile/kapat, üye çıkar,
--     halkadan ayrıl, rafı düzenle, halkayı kapat, halkalarımı getir.
--  5) 1000 kişi / 500 kitap / 20 halka ölçeği için indeksler.
-- =====================================================================================

-- ---------- 0) eksik olabilecek sütunlar ----------
alter table public.uyeler   add column if not exists eposta text;
alter table public.kitaplar add column if not exists sahip uuid;          -- boş = ortak havuz (kurucunun yüklediği)

-- ---------- 1) tablolar ----------
create table if not exists public.halkalar (
  id          uuid primary key default gen_random_uuid(),
  ad          text not null check (char_length(ad) between 1 and 60),
  aciklama    text not null default '' check (char_length(aciklama) <= 140),
  renk        smallint not null default 0 check (renk between 0 and 15),
  sahip       uuid not null,
  olusturuldu timestamptz not null default now()
);
create table if not exists public.halka_uyeler (
  halka   uuid not null references public.halkalar(id) on delete cascade,
  uid     uuid not null,
  rol     text not null default 'uye' check (rol in ('yonetici', 'uye')),
  katildi timestamptz not null default now(),
  primary key (halka, uid)
);
create table if not exists public.halka_kitaplar (
  halka   uuid not null references public.halkalar(id) on delete cascade,
  kitap   text not null,
  eklendi timestamptz not null default now(),
  primary key (halka, kitap)
);
create table if not exists public.halka_davet (
  halka       uuid primary key references public.halkalar(id) on delete cascade,
  kod         text not null unique,
  son         timestamptz,                      -- boş = süresiz
  acik        boolean not null default true,
  olusturuldu timestamptz not null default now()
);
create table if not exists public.kisisel_raf (
  uid     uuid not null,
  kitap   text not null,
  eklendi timestamptz not null default now(),
  primary key (uid, kitap)
);
alter table public.kayitlar add column if not exists halka uuid;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'kayitlar_halka_fk') then
    alter table public.kayitlar add constraint kayitlar_halka_fk foreign key (halka) references public.halkalar(id) on delete set null;
  end if;
end $$;

-- ---------- 2) indeksler (ölçek) ----------
create index if not exists halka_uyeler_uid_i   on public.halka_uyeler (uid);
create index if not exists halka_kitaplar_k_i   on public.halka_kitaplar (kitap);
create index if not exists kayitlar_guncel_i    on public.kayitlar (guncellendi);
create index if not exists kayitlar_halka_i     on public.kayitlar (halka, guncellendi);
create index if not exists kayitlar_sahip_i     on public.kayitlar (sahip, guncellendi);
create index if not exists kayitlar_kitap_i     on public.kayitlar (kitap);

-- ---------- 3) yardımcı fonksiyonlar (kurallarda kullanılır) ----------
-- kurucu: halkaya ilk katılan hesap (uygulamadaki tanımla aynı)
create or replace function public.suffe_kurucu() returns uuid
language sql stable security definer set search_path = public as $$
  select uid from public.uyeler order by katildi asc nulls last limit 1
$$;
create or replace function public.kurucu_mu() returns boolean
language sql stable security definer set search_path = public as $$
  select auth.uid() is not null and auth.uid() = public.suffe_kurucu()
$$;
create or replace function public.benim_halka_idleri() returns setof uuid
language sql stable security definer set search_path = public as $$
  select halka from public.halka_uyeler where uid = auth.uid()
$$;
create or replace function public.halka_yonetir(h uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select public.kurucu_mu()
      or exists (select 1 from public.halka_uyeler where halka = h and uid = auth.uid() and rol = 'yonetici')
$$;
-- erişilebilen kitaplar: halkalarımın rafları + kişisel rafım + kendi yüklediklerim; kurucu hepsini
create or replace function public.erisilen_kitaplar() returns setof text
language sql stable security definer set search_path = public as $$
  select key from public.kitaplar where public.kurucu_mu()
  union select hk.kitap from public.halka_kitaplar hk join public.halka_uyeler hu on hu.halka = hk.halka where hu.uid = auth.uid()
  union select kitap from public.kisisel_raf where uid = auth.uid()
  union select key from public.kitaplar where sahip = auth.uid()
$$;
-- aynı halkada olduğum kişiler (adlarını görebileceğim üyeler)
create or replace function public.tanidiklar() returns setof uuid
language sql stable security definer set search_path = public as $$
  select distinct b.uid from public.halka_uyeler a join public.halka_uyeler b on b.halka = a.halka where a.uid = auth.uid()
$$;
create or replace function public.halka_kurabilir() returns boolean
language sql stable security definer set search_path = public as $$
  select public.kurucu_mu() or exists (select 1 from public.uyeler where uid = auth.uid() and rol = 'yonetici')
$$;
create or replace function public.yeni_kod() returns text
language plpgsql volatile security definer set search_path = public as $$
declare a text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; k text; i int;
begin
  loop
    k := '';
    for i in 1..7 loop k := k || substr(a, 1 + floor(random() * length(a))::int, 1); end loop;
    exit when not exists (select 1 from public.halka_davet where kod = k);
  end loop;
  return k;
end $$;

-- ---------- 4) kayitlar: sahip ve zaman damgası güvenceye alınır ----------
create or replace function public.kayitlar_halka_tetik() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    new.sahip := coalesce(new.sahip, auth.uid());
  else
    new.sahip := old.sahip;                       -- sahip değişmez
  end if;
  new.guncellendi := now();
  return new;
end $$;
drop trigger if exists kayitlar_halka_tetik on public.kayitlar;
create trigger kayitlar_halka_tetik before insert or update on public.kayitlar
  for each row execute function public.kayitlar_halka_tetik();

-- kurucunun yüklediği yeni bir havuz kitabı, kurucunun kendi halkalarının rafına kendiliğinden girer
create or replace function public.kitaplar_yeni_tetik() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.sahip is null then
    insert into public.halka_kitaplar (halka, kitap)
      select id, new.key from public.halkalar where sahip = public.suffe_kurucu() on conflict do nothing;
  end if;
  return new;
end $$;
drop trigger if exists kitaplar_yeni_tetik on public.kitaplar;
create trigger kitaplar_yeni_tetik after insert on public.kitaplar for each row execute function public.kitaplar_yeni_tetik();

-- e-postayla davet edilmiş (davetler tablosundaki) biri eski yoldan katılırsa kurucunun ilk halkasına girer
create or replace function public.uyeler_yeni_tetik() returns trigger
language plpgsql security definer set search_path = public as $$
declare h uuid;
begin
  if exists (select 1 from public.davetler where lower(eposta) = lower(coalesce(new.eposta, ''))) then
    select id into h from public.halkalar where sahip = public.suffe_kurucu() order by olusturuldu limit 1;
    if h is not null then
      insert into public.halka_uyeler (halka, uid, rol) values (h, new.uid, case when new.rol = 'yonetici' then 'yonetici' else 'uye' end)
        on conflict do nothing;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists uyeler_yeni_tetik on public.uyeler;
create trigger uyeler_yeni_tetik after insert on public.uyeler for each row execute function public.uyeler_yeni_tetik();

-- ---------- 5) İLK ÇALIŞTIRMA: bugünkü her şeyi "Darülfünun Halkası"na taşı ----------
do $$
declare h uuid; k uuid;
begin
  if exists (select 1 from public.halkalar) then return; end if;     -- göç daha önce yapıldı
  k := public.suffe_kurucu();
  if k is null then return; end if;                                   -- henüz üye yok
  insert into public.halkalar (ad, aciklama, renk, sahip) values ('Darülfünun Halkası', '', 0, k) returning id into h;
  insert into public.halka_uyeler (halka, uid, rol, katildi)
    select h, u.uid, case when u.uid = k or u.rol = 'yonetici' then 'yonetici' else 'uye' end, coalesce(u.katildi, now())
    from public.uyeler u on conflict do nothing;
  insert into public.halka_kitaplar (halka, kitap) select h, key from public.kitaplar on conflict do nothing;
  insert into public.halka_davet (halka, kod, acik) values (h, public.yeni_kod(), true);
  -- bugüne kadarki bütün kayıtlar bu halkanın ortak kayıtları olur (sahipleri değişmez)
  alter table public.kayitlar disable trigger user;
  update public.kayitlar set halka = h, guncellendi = now() where halka is null and kitap <> '_mucem';
  update public.kayitlar set halka = h, guncellendi = now() where halka is null and kitap = '_mucem';
  alter table public.kayitlar enable trigger user;
end $$;

-- ---------- 6) gizlilik kuralları ----------
alter table public.halkalar       enable row level security;
alter table public.halka_uyeler   enable row level security;
alter table public.halka_kitaplar enable row level security;
alter table public.halka_davet    enable row level security;
alter table public.kisisel_raf    enable row level security;

drop policy if exists halkalar_oku on public.halkalar;
create policy halkalar_oku on public.halkalar for select to authenticated
  using (id in (select public.benim_halka_idleri()) or (select public.kurucu_mu()));
drop policy if exists halka_uyeler_oku on public.halka_uyeler;
create policy halka_uyeler_oku on public.halka_uyeler for select to authenticated
  using (halka in (select public.benim_halka_idleri()) or (select public.kurucu_mu()));
drop policy if exists halka_kitaplar_oku on public.halka_kitaplar;
create policy halka_kitaplar_oku on public.halka_kitaplar for select to authenticated
  using (halka in (select public.benim_halka_idleri()) or (select public.kurucu_mu()));
drop policy if exists halka_davet_oku on public.halka_davet;
create policy halka_davet_oku on public.halka_davet for select to authenticated
  using (public.halka_yonetir(halka));
drop policy if exists kisisel_raf_oku on public.kisisel_raf;
create policy kisisel_raf_oku on public.kisisel_raf for select to authenticated using (uid = (select auth.uid()));
drop policy if exists kisisel_raf_ekle on public.kisisel_raf;
create policy kisisel_raf_ekle on public.kisisel_raf for insert to authenticated
  with check (uid = (select auth.uid()) and kitap in (select public.erisilen_kitaplar()));
drop policy if exists kisisel_raf_sil on public.kisisel_raf;
create policy kisisel_raf_sil on public.kisisel_raf for delete to authenticated using (uid = (select auth.uid()));

-- mevcut tablolara KISITLAYICI kurallar (eski izinlerin üstüne; eski kurallar yerinde kalır)
alter table public.kayitlar enable row level security;
drop policy if exists halka_kayit_oku on public.kayitlar;
create policy halka_kayit_oku on public.kayitlar as restrictive for select to authenticated
  using (sahip = (select auth.uid())
         or (halka is not null and (halka in (select public.benim_halka_idleri()) or (select public.kurucu_mu()))));
drop policy if exists halka_kayit_ekle on public.kayitlar;
create policy halka_kayit_ekle on public.kayitlar as restrictive for insert to authenticated
  with check (halka is null or halka in (select public.benim_halka_idleri()));
drop policy if exists halka_kayit_guncelle on public.kayitlar;
create policy halka_kayit_guncelle on public.kayitlar as restrictive for update to authenticated
  using (sahip = (select auth.uid()))
  with check (halka is null or halka in (select public.benim_halka_idleri()));

alter table public.kitaplar enable row level security;
drop policy if exists halka_kitap_oku on public.kitaplar;
create policy halka_kitap_oku on public.kitaplar as restrictive for select to authenticated
  using ((select public.kurucu_mu()) or sahip = (select auth.uid()) or key in (select public.erisilen_kitaplar()));  -- kurucu ve sahip: yeni yüklenen satırı da görmeli (upsert)
drop policy if exists halka_kitap_yaz on public.kitaplar;
create policy halka_kitap_yaz on public.kitaplar as restrictive for insert to authenticated
  with check ((select public.kurucu_mu()) or sahip = (select auth.uid()));
drop policy if exists halka_kitap_degis on public.kitaplar;
create policy halka_kitap_degis on public.kitaplar as restrictive for update to authenticated
  using ((select public.kurucu_mu()) or sahip = (select auth.uid()));
drop policy if exists halka_kitap_sil on public.kitaplar;
create policy halka_kitap_sil on public.kitaplar as restrictive for delete to authenticated
  using ((select public.kurucu_mu()) or sahip = (select auth.uid()));

alter table public.uyeler enable row level security;
drop policy if exists halka_uye_oku on public.uyeler;
create policy halka_uye_oku on public.uyeler as restrictive for select to authenticated
  using (uid = (select auth.uid()) or (select public.kurucu_mu()) or uid in (select public.tanidiklar()));

-- kitap dosyaları (depo: kitaplar): yalnız erişilebilen kitapların dosyaları; yazmak yalnız kurucuya
drop policy if exists halka_depo_oku on storage.objects;
create policy halka_depo_oku on storage.objects as restrictive for select to authenticated
  using (bucket_id <> 'kitaplar' or (select public.kurucu_mu()) or split_part(name, '/', 1) = '_mucem'
         or split_part(name, '/', 1) in (select public.erisilen_kitaplar()));
drop policy if exists halka_depo_ekle on storage.objects;
create policy halka_depo_ekle on storage.objects as restrictive for insert to authenticated
  with check (bucket_id <> 'kitaplar' or (select public.kurucu_mu()));
drop policy if exists halka_depo_degis on storage.objects;
create policy halka_depo_degis on storage.objects as restrictive for update to authenticated
  using (bucket_id <> 'kitaplar' or (select public.kurucu_mu()));
drop policy if exists halka_depo_sil on storage.objects;
create policy halka_depo_sil on storage.objects as restrictive for delete to authenticated
  using (bucket_id <> 'kitaplar' or (select public.kurucu_mu()));

-- ---------- 7) halka işlemleri (uygulama bunları çağırır) ----------
create or replace function public.benim_halkalarim() returns json
language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); kur boolean := public.kurucu_mu(); sonuc json;
begin
  if me is null then raise exception 'giris_yok'; end if;
  select json_build_object(
    'kurucu', kur,
    'rol', (select rol from public.uyeler where uid = me),
    'kurabilir', public.halka_kurabilir(),
    'kisisel', coalesce((select json_agg(kitap order by eklendi) from public.kisisel_raf where uid = me), '[]'::json),
    'halkalar', coalesce((
      select json_agg(json_build_object(
        'id', h.id, 'ad', h.ad, 'aciklama', h.aciklama, 'renk', h.renk, 'sahip', h.sahip,
        'sahip_ad', (select ad from public.uyeler where uid = h.sahip),
        'rol', hu.rol, 'katildi', hu.katildi,
        'kisi', (select count(*) from public.halka_uyeler x where x.halka = h.id),
        'kitaplar', coalesce((select json_agg(kitap order by eklendi) from public.halka_kitaplar where halka = h.id), '[]'::json),
        'yeni', coalesce((select json_agg(kitap) from public.halka_kitaplar where halka = h.id and eklendi > greatest(hu.katildi, now() - interval '14 days')), '[]'::json),
        'vurgu', (select count(*) from public.kayitlar k where k.halka = h.id and k.tur = 'vurgu' and not k.silindi)
      ) order by hu.katildi)
      from public.halka_uyeler hu join public.halkalar h on h.id = hu.halka where hu.uid = me), '[]'::json),
    'tum', case when kur then coalesce((
      select json_agg(json_build_object(
        'id', h.id, 'ad', h.ad, 'renk', h.renk, 'sahip_ad', (select ad from public.uyeler where uid = h.sahip),
        'kisi', (select count(*) from public.halka_uyeler x where x.halka = h.id),
        'kitap', (select count(*) from public.halka_kitaplar x where x.halka = h.id),
        'kitaplar', coalesce((select json_agg(kitap) from public.halka_kitaplar x where x.halka = h.id), '[]'::json),
        'son', (select max(guncellendi) from public.kayitlar k where k.halka = h.id),
        'uye', exists (select 1 from public.halka_uyeler x where x.halka = h.id and x.uid = me)
      ) order by h.olusturuldu) from public.halkalar h), '[]'::json) else null end
  ) into sonuc;
  return sonuc;
end $$;

create or replace function public.halka_kur(p_ad text, p_aciklama text default '', p_renk int default 0, p_kitaplar text[] default '{}') returns json
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); h uuid; k text;
begin
  if not public.halka_kurabilir() then raise exception 'yetki_yok'; end if;
  if coalesce(trim(p_ad), '') = '' then raise exception 'ad_gerekli'; end if;
  insert into public.halkalar (ad, aciklama, renk, sahip) values (left(trim(p_ad), 60), left(coalesce(trim(p_aciklama), ''), 140), coalesce(p_renk, 0) % 16, me) returning id into h;
  insert into public.halka_uyeler (halka, uid, rol) values (h, me, 'yonetici');
  insert into public.halka_kitaplar (halka, kitap)
    select h, x from unnest(p_kitaplar) x where x in (select public.erisilen_kitaplar()) on conflict do nothing;
  k := public.yeni_kod();
  insert into public.halka_davet (halka, kod, son) values (h, k, now() + interval '30 days');
  return json_build_object('id', h, 'kod', k);
end $$;

create or replace function public.halka_guncelle(p_halka uuid, p_ad text, p_aciklama text, p_renk int) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.halka_yonetir(p_halka) then raise exception 'yetki_yok'; end if;
  update public.halkalar set ad = left(coalesce(nullif(trim(p_ad), ''), ad), 60), aciklama = left(coalesce(trim(p_aciklama), ''), 140), renk = coalesce(p_renk, renk) % 16 where id = p_halka;
end $$;

create or replace function public.halka_kitap(p_halka uuid, p_kitap text, p_var boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.halka_yonetir(p_halka) then raise exception 'yetki_yok'; end if;
  if p_var then
    if p_kitap not in (select public.erisilen_kitaplar()) then raise exception 'kitap_yok'; end if;
    insert into public.halka_kitaplar (halka, kitap) values (p_halka, p_kitap) on conflict do nothing;
  else
    delete from public.halka_kitaplar where halka = p_halka and kitap = p_kitap;   -- notlar silinmez; geri eklenince geri gelir
  end if;
end $$;

create or replace function public.davet_getir(p_halka uuid) returns json
language plpgsql stable security definer set search_path = public as $$
declare d record;
begin
  if not public.halka_yonetir(p_halka) then raise exception 'yetki_yok'; end if;
  select * into d from public.halka_davet where halka = p_halka;
  if not found then return null; end if;
  return json_build_object('kod', d.kod, 'son', d.son, 'acik', d.acik);
end $$;

-- p_islem: 'yenile' (yeni kod, eskisi geçersiz) | 'kapat' | 'ac' ; p_gun: 7 / 30 / 0 (süresiz); null = süreye dokunma
create or replace function public.davet_ayar(p_halka uuid, p_islem text default null, p_gun int default null) returns json
language plpgsql security definer set search_path = public as $$
begin
  if not public.halka_yonetir(p_halka) then raise exception 'yetki_yok'; end if;
  insert into public.halka_davet (halka, kod, son) values (p_halka, public.yeni_kod(), now() + interval '30 days') on conflict (halka) do nothing;
  if p_islem = 'yenile' then update public.halka_davet set kod = public.yeni_kod(), acik = true, olusturuldu = now() where halka = p_halka; end if;
  if p_islem = 'kapat'  then update public.halka_davet set acik = false where halka = p_halka; end if;
  if p_islem = 'ac'     then update public.halka_davet set acik = true where halka = p_halka; end if;
  if p_gun is not null then
    update public.halka_davet set son = case when p_gun > 0 then now() + make_interval(days => p_gun) else null end where halka = p_halka;
  end if;
  return public.davet_getir(p_halka);
end $$;

-- katılmadan önce: kodun ait olduğu halkanın yalnız adı, yöneticisi ve kişi sayısı
create or replace function public.kod_bilgi(p_kod text) returns json
language plpgsql stable security definer set search_path = public as $$
declare d record; v_kod text := upper(regexp_replace(coalesce(p_kod, ''), '[^A-Za-z0-9]', '', 'g'));
begin
  select h.id, h.ad, h.aciklama, h.renk, h.sahip, dv.acik, dv.son into d
    from public.halka_davet dv join public.halkalar h on h.id = dv.halka where dv.kod = v_kod;
  if not found or not d.acik or (d.son is not null and d.son < now()) then return null; end if;
  return json_build_object('id', d.id, 'ad', d.ad, 'aciklama', d.aciklama, 'renk', d.renk,
    'yonetici', (select ad from public.uyeler where uid = d.sahip),
    'kisi', (select count(*) from public.halka_uyeler where halka = d.id),
    'uye', exists (select 1 from public.halka_uyeler where halka = d.id and uid = auth.uid()));
end $$;

-- koda katıl: hesap yeni açıldıysa üyelik de burada kurulur (e-posta daveti gerekmez)
create or replace function public.kodla_katil(p_kod text, p_ad text default '') returns json
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); em text; d record; u record; v_kod text := upper(regexp_replace(coalesce(p_kod, ''), '[^A-Za-z0-9]', '', 'g'));
begin
  if me is null then raise exception 'giris_yok'; end if;
  select dv.halka, dv.acik, dv.son, h.ad into d from public.halka_davet dv join public.halkalar h on h.id = dv.halka where dv.kod = v_kod;
  if not found or not d.acik or (d.son is not null and d.son < now()) then raise exception 'kod_gecersiz'; end if;
  select email into em from auth.users where id = me;
  if not exists (select 1 from public.uyeler where uid = me) then
    insert into public.uyeler (uid, ad, rol, katildi, eposta)
      values (me, left(coalesce(nullif(trim(p_ad), ''), nullif(split_part(coalesce(em, ''), '@', 1), ''), 'Okur'), 60), 'uye', now(), coalesce(em, ''));
  end if;
  insert into public.halka_uyeler (halka, uid, rol) values (d.halka, me, 'uye') on conflict do nothing;
  select uid, ad, rol, eposta into u from public.uyeler where uid = me;
  return json_build_object('halka', d.halka, 'halka_ad', d.ad, 'uid', u.uid, 'ad', u.ad, 'rol', u.rol, 'eposta', coalesce(u.eposta, em));
end $$;

create or replace function public.halka_uyeleri(p_halka uuid) returns json
language plpgsql stable security definer set search_path = public as $$
begin
  if not (p_halka in (select public.benim_halka_idleri()) or public.kurucu_mu()) then raise exception 'yetki_yok'; end if;
  return coalesce((select json_agg(json_build_object('uid', hu.uid, 'ad', u.ad, 'rol', hu.rol, 'katildi', hu.katildi,
      'sahip', hu.uid = h.sahip) order by hu.katildi)
    from public.halka_uyeler hu join public.halkalar h on h.id = hu.halka left join public.uyeler u on u.uid = hu.uid
    where hu.halka = p_halka), '[]'::json);
end $$;

create or replace function public.uye_cikar(p_halka uuid, p_uid uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.halka_yonetir(p_halka) then raise exception 'yetki_yok'; end if;
  if exists (select 1 from public.halkalar where id = p_halka and sahip = p_uid) then raise exception 'sahip_cikarilamaz'; end if;
  delete from public.halka_uyeler where halka = p_halka and uid = p_uid;
end $$;

create or replace function public.uye_rol(p_halka uuid, p_uid uuid, p_rol text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.halka_yonetir(p_halka) then raise exception 'yetki_yok'; end if;
  if p_rol not in ('yonetici', 'uye') then raise exception 'rol_gecersiz'; end if;
  update public.halka_uyeler set rol = p_rol where halka = p_halka and uid = p_uid;
end $$;

create or replace function public.halka_ayril(p_halka uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from public.halkalar where id = p_halka and sahip = auth.uid()) then raise exception 'sahip_ayrilamaz'; end if;
  delete from public.halka_uyeler where halka = p_halka and uid = auth.uid();
end $$;

-- halkayı kapat: ortak kayıtları silindi olarak işaretlenir (üyelerin cihazlarından da kalkar), sonra halka silinir
create or replace function public.halka_sil(p_halka uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.halka_yonetir(p_halka) then raise exception 'yetki_yok'; end if;
  update public.kayitlar set silindi = true, veri = '{}'::jsonb where halka = p_halka and not silindi;
  delete from public.halkalar where id = p_halka;
end $$;

-- kurucu: kimin halka kurabileceğini belirler ('yonetici' kurabilir, 'uye' kuramaz)
create or replace function public.rol_ver(p_uid uuid, p_rol text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.kurucu_mu() then raise exception 'yetki_yok'; end if;
  if p_rol not in ('yonetici', 'uye') then raise exception 'rol_gecersiz'; end if;
  update public.uyeler set rol = p_rol where uid = p_uid;
end $$;

-- ---------- 8) izinler ----------
grant select on public.halkalar, public.halka_uyeler, public.halka_kitaplar, public.halka_davet to authenticated;
grant select, insert, delete on public.kisisel_raf to authenticated;
revoke all on public.halkalar, public.halka_uyeler, public.halka_kitaplar, public.halka_davet, public.kisisel_raf from anon;
do $$
declare f text;
begin
  foreach f in array array['benim_halkalarim()', 'halka_kur(text,text,int,text[])', 'halka_guncelle(uuid,text,text,int)', 'halka_kitap(uuid,text,boolean)',
    'davet_getir(uuid)', 'davet_ayar(uuid,text,int)', 'kod_bilgi(text)', 'kodla_katil(text,text)', 'halka_uyeleri(uuid)', 'uye_cikar(uuid,uuid)',
    'uye_rol(uuid,uuid,text)', 'halka_ayril(uuid)', 'halka_sil(uuid)', 'rol_ver(uuid,text)'] loop
    execute format('revoke all on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated', f);
  end loop;
end $$;

-- ---------- 9) özet: çalıştırınca altta bu tablo görünür ----------
select 'halka' as ne, count(*)::text as sayi from public.halkalar
union all select 'halka üyeliği', count(*)::text from public.halka_uyeler
union all select 'halka rafındaki kitap', count(*)::text from public.halka_kitaplar
union all select 'halkaya bağlı kayıt', count(*)::text from public.kayitlar where halka is not null
union all select 'özel kayıt', count(*)::text from public.kayitlar where halka is null
union all select 'davet kodu (ilk halka)', (select kod from public.halka_davet order by olusturuldu limit 1);
