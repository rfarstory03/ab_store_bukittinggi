# Menyiapkan Supabase untuk AB Store

Supabase menyimpan katalog dan stok produk serta menyediakan login admin. Website
tetap memakai data contoh dari `data-hp.js` sampai konfigurasi Supabase diisi.

## 1. Buat project Supabase

1. Masuk ke [Supabase](https://supabase.com/) dan buat project baru.
2. Buka **SQL Editor** pada project tersebut.
3. Jalankan file migration dari folder `supabase/migrations` secara berurutan
   menurut nama file, dimulai dari
   `20261208120000_inventory_and_orders.sql`, lalu
   `20261211105000_admin_roles.sql`.

Migration membuat tabel, fungsi stok, role owner/staff, dan kebijakan keamanan
(RLS) yang dipakai aplikasi. Jika migration pertama sudah pernah dijalankan,
jangan jalankan ulang; jalankan migration admin roles saja.

## 2. Buat akun admin

1. Di Supabase, buka **Authentication → Users** dan buat akun admin dengan email
   serta password yang kuat.
2. Salin **User UID** akun tersebut.
3. Di **SQL Editor**, jalankan perintah berikut untuk owner inti:

   ```sql
   insert into public.store_admins (user_id, role)
   values ('GANTI_DENGAN_OWNER_USER_UID', 'owner')
   on conflict (user_id) do update set role = excluded.role;
   ```

Ulangi pembuatan user di **Authentication → Users** untuk setiap staf, lalu
daftarkan UID masing-masing dengan role `staff`:

   ```sql
   insert into public.store_admins (user_id, role)
   values ('GANTI_DENGAN_STAFF_USER_UID', 'staff')
   on conflict (user_id) do update set role = excluded.role;
   ```

Owner inti mendapat akses penuh. Staf dapat melihat dan mengubah semua stok,
menambah serta mengedit detail produk, dan melihat atau membatalkan pesanan.
Hanya owner yang dapat mengarsipkan atau mengaktifkan kembali produk. Buat akun
terpisah untuk tiap orang agar akses bisa dicabut dan aktivitas tidak memakai
password bersama. Akun admin yang sudah ada saat migration dijalankan menjadi
role `staff` secara default; ubah akun owner secara eksplisit dengan query owner
di atas. Jangan aktifkan pendaftaran publik.

## 3. Hubungkan website

1. Di Supabase, buka **Project Settings → API**.
2. Salin **Project URL** dan **publishable key** (atau key `anon` lama).
3. Isi nilai tersebut di `supabase-config.js`:

   ```js
   window.SUPABASE_CONFIG = {
     url: "URL_PROJECT_SUPABASE",
     anonKey: "PUBLISHABLE_ATAU_ANON_KEY"
   };
   ```

4. Di **Authentication → URL Configuration**, tambahkan URL berikut ke
   **Redirect URLs** agar tautan pemulihan password kembali ke halaman admin:
   - `https://ab-store-bukittinggi.netlify.app/admin.html?reset-password=1`
   - `http://127.0.0.1:5500/admin.html?reset-password=1` untuk pengujian lokal.

Key tersebut memang akan terlihat oleh pengunjung website. Kebijakan RLS pada
migration membatasi akses publik hanya untuk membaca produk aktif. **Jangan
pernah memasukkan `service_role` key atau password admin ke file website,
GitHub, maupun Netlify.**

Commit dan push file website ke GitHub, lalu tunggu Netlify men-deploy ulang.
Koneksi GitHub-Netlify hanya menerbitkan website; project Supabase tetap dibuat
dan dikelola terpisah di Supabase.

## 4. Kelola katalog

Buka `https://ALAMAT-SITUS-ANDA/admin.html`, lalu login menggunakan akun admin.
Di halaman tersebut admin dapat menambah produk, mengubah stok, serta
mengedit detail produk. Owner juga dapat mengarsipkan atau mengaktifkan kembali
produk. Produk aktif akan muncul di etalase website. Produk yang memiliki
riwayat stok atau pesanan tidak dihapus permanen agar riwayat tersebut tetap
utuh.

Jika lupa password, pilih **Lupa password?** di halaman admin, buka tautan yang
dikirim ke email akun, lalu tetapkan password baru. Redirect URL di konfigurasi
Auth harus sesuai dengan alamat halaman admin yang digunakan.

Foto belum diunggah lewat halaman admin. Simpan file foto di folder `foto` dalam
project, deploy ulang, lalu isi kolom foto dengan nama file saja, misalnya
`iphone-13.jpg`.

## Batasan saat ini

- Jika konfigurasi belum diisi atau koneksi database tidak tersedia, etalase
  menggunakan data contoh di `data-hp.js`.
- Tombol beli membuka WhatsApp secara langsung. Pesan WhatsApp belum otomatis
  tersimpan sebagai pesanan Supabase, jadi daftar pesanan di admin tidak akan
  terisi dari chat tersebut.
- Fungsi pencatatan/pemrosesan pesanan pada migration memerlukan backend tepercaya
  seperti Netlify Function. `service_role` key harus disimpan sebagai environment
  variable server-side dan tidak boleh dipakai di browser.
