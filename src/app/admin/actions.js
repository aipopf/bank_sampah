"use server";

import { revalidatePath } from "next/cache";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";

async function save(query) {
  const { error } = await query;
  if (error) throw new Error(`Gagal menyimpan: ${error.message}`);
  revalidatePath("/admin");
}

function toPrice(value) {
  const price = Number(value);
  if (!Number.isFinite(price) || price < 0) throw new Error("Harga tidak valid.");
  return price;
}

// Menyetujui atau menolak penarikan. Nilai status disesuaikan dengan tabel Anda.
export async function setWithdrawalStatus(formData) {
  await requireRole("admin");
  const status = formData.get("status");
  if (!["disetujui", "ditolak"].includes(status)) throw new Error("Status tidak valid.");
  const supabase = await createClient();
  await save(supabase.from("penarikan").update({ status }).eq("id", formData.get("id")));
}

export async function updatePrice(formData) {
  await requireRole("admin");
  const supabase = await createClient();
  await save(
    supabase
      .from("jenis_sampah")
      .update({ harga_per_kg: toPrice(formData.get("harga")) })
      .eq("id", formData.get("id")),
  );
}

export async function addWasteType(formData) {
  await requireRole("admin");
  const nama = String(formData.get("nama") ?? "").trim();
  if (!nama) throw new Error("Nama jenis sampah wajib diisi.");
  const supabase = await createClient();
  await save(
    supabase.from("jenis_sampah").insert({
      nama_sampah: nama,
      harga_per_kg: toPrice(formData.get("harga")),
      satuan: "kg",
      is_active: true,
    }),
  );
}

// Admin hanya boleh mengubah nama, dan hanya untuk profil berrole nasabah.
export async function updateNasabah(formData) {
  await requireRole("admin");
  const nama = String(formData.get("nama") ?? "").trim();
  if (!nama) throw new Error("Nama nasabah wajib diisi.");
  const supabase = await createClient();
  await save(
    supabase.from("profiles").update({ nama }).eq("id", formData.get("id")).eq("role", "nasabah"),
  );
}