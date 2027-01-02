-- Kurucunun yeni kitap yüklemesi: upsert, yeni satırı okuma kuralından da geçirmek zorunda; yeni satır henüz erişilen_kitaplar listesinde değildir.
drop policy if exists halka_kitap_oku on public.kitaplar;
create policy halka_kitap_oku on public.kitaplar as restrictive for select to authenticated
  using ((select public.kurucu_mu()) or sahip = (select auth.uid()) or key in (select public.erisilen_kitaplar()));
drop policy if exists halka_depo_oku on storage.objects;
create policy halka_depo_oku on storage.objects as restrictive for select to authenticated
  using (bucket_id <> 'kitaplar' or (select public.kurucu_mu()) or split_part(name, '/', 1) = '_mucem'
         or split_part(name, '/', 1) in (select public.erisilen_kitaplar()));
select 'yükleme kuralları güncellendi' as sonuc;
