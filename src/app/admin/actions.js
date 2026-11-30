"use server";

import { revalidatePath } from "next/cache";
import { requireRole } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";

async function save(query, paths = ["/admin"]) {
  const { error } = await query;
  if (error) throw new Error(`Gagal menyimpan: ${error.message}`);
  paths.forEach((path) => revalidatePath(path));
}

function toPrice(value) {
  const price = Number(value);
  if (!Number.isFinite(price) || price < 0) throw new Error("Harga tidak valid.");
  return price;
}

export async function setWithdrawalStatus(formData) {
  await requireRole("admin");
  const status = formData.get("status");
  const withdrawalId = Number(formData.get("id"));

  if (!["disetujui", "ditolak"].includes(status)) {
    throw new Error("Status tidak valid.");
  }

  if (!Number.isSafeInteger(withdrawalId) || withdrawalId <= 0) {
    throw new Error("ID penarikan tidak valid.");
  }

  const supabase = await createClient();
  await save(
    supabase.rpc("ubah_status_penarikan", {
      p_penarikan_id: withdrawalId,
      p_status: status,
    }),
    ["/admin", "/nasabah", "/petugas"],
  );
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