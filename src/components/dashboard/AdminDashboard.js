import {
  Banknote,
  FileText,
  LayoutDashboard,
  Recycle,
  Scale,
  Tags,
  Users,
  Wallet,
} from "lucide-react";
import Image from "next/image";
import { addWasteType, setWithdrawalStatus, updateNasabah, updatePrice } from "@/app/admin/actions";
import LogoutButton from "@/components/auth/LogoutButton";
import { createClient } from "@/lib/supabase/server";

// Nilai status penarikan yang menunggu persetujuan. Sesuaikan dengan tabel Anda.
const PENDING = "menunggu";

const navItems = [
  { label: "Rekap berat & saldo", href: "#ringkasan", icon: LayoutDashboard },
  { label: "Nasabah", href: "#nasabah", icon: Users },
  { label: "Jenis sampah", href: "#jenis-sampah", icon: Recycle },
  { label: "Harga", href: "#harga", icon: Tags },
  { label: "Penarikan", href: "#penarikan", icon: Banknote },
  { label: "Laporan", href: "#laporan", icon: FileText },
];

const rupiah = (n) =>
  new Intl.NumberFormat("id-ID", { style: "currency", currency: "IDR", maximumFractionDigits: 0 }).format(Number(n) || 0);
const kilo = (n) => `${new Intl.NumberFormat("id-ID", { maximumFractionDigits: 2 }).format(Number(n) || 0)} kg`;
const tanggal = (d) =>
  d ? new Date(d).toLocaleDateString("id-ID", { day: "numeric", month: "short", year: "numeric" }) : "-";

const card = "rounded-2xl border border-emerald-950/10 bg-white";
const head = "bg-emerald-950 text-xs font-semibold text-white/75";
const cell = "px-3 py-4 first:px-5 last:px-5 sm:first:px-6 sm:last:px-6";
const headCell = "px-3 py-3.5 first:px-5 last:px-5 sm:first:px-6 sm:last:px-6";
const input = "min-h-9 rounded-full border border-emerald-900/15 bg-white px-4 text-sm text-emerald-950 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-emerald-800";
const btn = "inline-flex min-h-9 items-center justify-center rounded-full px-4 text-xs font-semibold transition focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-emerald-800";
const badges = {
  disetujui: "bg-emerald-50 text-emerald-800",
  ditolak: "bg-rose-50 text-rose-800",
  [PENDING]: "border border-amber-200 bg-amber-50 text-amber-900",
};

function Section({ id, title, note, children }) {
  return (
    <section aria-labelledby={`${id}-title`} className={`${card} min-w-0 scroll-mt-6 overflow-hidden`} id={id}>
      <div className="px-5 pt-5 sm:px-6">
        <h2 className="text-lg font-semibold tracking-[-0.02em] text-emerald-950" id={`${id}-title`}>
          {title}
        </h2>
        {note && <p className="mt-1 text-sm text-slate-600">{note}</p>}
      </div>
      <div className="mt-4 overflow-x-auto">{children}</div>
    </section>
  );
}

export default async function AdminDashboard() {
  const supabase = await createClient();
  const [nasabahRes, jenisRes, setoranRes, penarikanRes, saldoRes] = await Promise.all([
    supabase.from("profiles").select("id, nama").eq("role", "nasabah").order("nama"),
    supabase.from("jenis_sampah").select("id, nama_sampah, harga_per_kg, satuan, is_active").order("nama_sampah"),
    supabase.from("setoran").select("nasabah_id, tanggal_setoran, total_berat, total_harga"),
    supabase
      .from("penarikan")
      .select("id, nasabah_id, jumlah, tanggal_penarikan, status")
      .order("tanggal_penarikan", { ascending: false }),
    supabase.rpc("rekap_saldo_nasabah"),
  ]);

  const failed = [nasabahRes, jenisRes, setoranRes, penarikanRes, saldoRes].find((r) => r.error);
  if (failed) throw new Error(`Gagal memuat data dashboard: ${failed.error.message}`);

  const balances = new Map(
    saldoRes.data.map((entry) => [entry.nasabah_id, entry.saldo]),
  );
  const nasabah = nasabahRes.data.map((profile) => {
    if (!balances.has(profile.id)) {
      throw new Error(`Saldo nasabah ${profile.id} tidak tersedia.`);
    }

    return { ...profile, saldo: balances.get(profile.id) };
  });
  const names = Object.fromEntries(nasabah.map((n) => [n.id, n.nama]));
  const beratPerNasabah = {};
  let totalBerat = 0;
  for (const s of setoranRes.data) {
    const berat = Number(s.total_berat) || 0;
    totalBerat += berat;
    beratPerNasabah[s.nasabah_id] = (beratPerNasabah[s.nasabah_id] || 0) + berat;
  }
  const totalSaldo = nasabah.reduce((sum, n) => sum + (Number(n.saldo) || 0), 0);
  const pending = penarikanRes.data.filter((p) => p.status === PENDING);
  const withdrawals = [...pending, ...penarikanRes.data.filter((p) => p.status !== PENDING)].slice(0, 15);

  const monthly = {};
  const bucket = (date) => {
    const key = date ? String(date).slice(0, 7) : null;
    if (!key) return null;
    return (monthly[key] ??= { key, setoran: 0, berat: 0, nilai: 0, ditarik: 0 });
  };
  for (const s of setoranRes.data) {
    const m = bucket(s.tanggal_setoran);
    if (!m) continue;
    m.setoran += 1;
    m.berat += Number(s.total_berat) || 0;
    m.nilai += Number(s.total_harga) || 0;
  }
  for (const p of penarikanRes.data) {
    const m = bucket(p.tanggal_penarikan);
    if (m && p.status === "disetujui") m.ditarik += Number(p.jumlah) || 0;
  }
  const report = Object.values(monthly).sort((a, b) => b.key.localeCompare(a.key));
  const sum = (field) => report.reduce((total, m) => total + m[field], 0);
  const namaBulan = (key) =>
    new Date(`${key}-01`).toLocaleDateString("id-ID", { month: "long", year: "numeric", timeZone: "UTC" });

  const stats = [
    { label: "Total nasabah", value: nasabah.length, icon: Users },
    { label: "Total berat setoran", value: kilo(totalBerat), icon: Scale },
    { label: "Total saldo nasabah", value: rupiah(totalSaldo), icon: Wallet },
    { label: "Penarikan menunggu", value: pending.length, icon: Banknote },
  ];

  return (
    <div className="flex-1 bg-[#f4f3e8] lg:grid lg:grid-cols-[17rem_1fr]">
      <aside className="border-b border-emerald-950/10 bg-white lg:sticky lg:top-0 lg:flex lg:h-screen lg:flex-col lg:border-r lg:border-b-0">
        <div className="flex items-center gap-3 px-5 py-5">
          <span className="relative block size-10 shrink-0 overflow-hidden rounded-xl">
            <Image
              alt=""
              aria-hidden="true"
              className="object-contain"
              fill
              sizes="40px"
              src="/logo.png"
            />
          </span>
          <div className="leading-tight">
            <p className="text-sm font-semibold text-emerald-950">USAMPAH</p>
          </div>
        </div>
        <nav
          aria-label="Menu administrator"
          className="flex gap-2 overflow-x-auto px-4 pb-4 lg:flex-1 lg:flex-col lg:overflow-visible lg:pb-0"
        >
          {navItems.map(({ label, href, icon: Icon }) => (
            <a
              className="flex shrink-0 items-center gap-3 rounded-full px-4 py-2.5 text-sm font-medium text-slate-600 transition hover:bg-emerald-50 hover:text-emerald-950 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-emerald-800"
              href={href}
              key={label}
            >
              <Icon aria-hidden="true" className="size-4" />
              {label}
            </a>
          ))}
        </nav>
        <div className="border-t border-emerald-950/10 p-4">
          <LogoutButton />
        </div>
      </aside>

      <main className="grid min-w-0 content-start gap-6 px-4 py-8 sm:px-8 sm:py-10">
        <header>
          <h1 className="text-3xl leading-tight font-semibold tracking-[-0.04em] text-emerald-950 sm:text-4xl">
            Dashboard administrator
          </h1>
          <p className="mt-2 text-sm leading-6 text-slate-600 sm:text-base">
            Kelola nasabah, jenis dan harga sampah, serta persetujuan penarikan.
          </p>
        </header>

        <section aria-label="Rekap keseluruhan" className="grid scroll-mt-6 gap-4 sm:grid-cols-2 xl:grid-cols-4" id="ringkasan">
          {stats.map(({ label, value, icon: Icon }) => (
            <article className="rounded-2xl border border-emerald-950/5 bg-white p-5" key={label}>
              <div className="flex items-center justify-between">
                <p className="text-sm text-slate-600">{label}</p>
                <span className="flex size-9 items-center justify-center rounded-full bg-emerald-50 text-emerald-800">
                  <Icon aria-hidden="true" className="size-4" />
                </span>
              </div>
              <p className="mt-4 text-3xl font-semibold tracking-[-0.04em] text-emerald-950">{value}</p>
            </article>
          ))}
        </section>

        <Section id="penarikan" title="Persetujuan penarikan" note="Penarikan yang menunggu ditampilkan paling atas.">
          <table className="w-full min-w-[34rem] text-left text-sm">
            <thead className={head}>
              <tr>
                <th className={headCell} scope="col">Nasabah</th>
                <th className={headCell} scope="col">Tanggal</th>
                <th className={headCell} scope="col">Jumlah</th>
                <th className={headCell} scope="col">Status</th>
              </tr>
            </thead>
            <tbody>
              {withdrawals.length === 0 && (
                <tr><td className={`${cell} text-slate-500`} colSpan={4}>Belum ada penarikan.</td></tr>
              )}
              {withdrawals.map((p) => (
                <tr className="border-b border-emerald-950/5 last:border-0" key={p.id}>
                  <td className={`${cell} font-medium text-emerald-950`}>{names[p.nasabah_id] ?? "-"}</td>
                  <td className={`${cell} text-slate-600`}>{tanggal(p.tanggal_penarikan)}</td>
                  <td className={`${cell} font-semibold text-emerald-800`}>{rupiah(p.jumlah)}</td>
                  <td className={cell}>
                    {p.status === PENDING ? (
                      <form action={setWithdrawalStatus} className="flex gap-2">
                        <input name="id" type="hidden" value={p.id} />
                        <button className={`${btn} bg-emerald-800 text-white hover:bg-emerald-900`} name="status" type="submit" value="disetujui">
                          Setujui
                        </button>
                        <button className={`${btn} border border-emerald-900/15 bg-white text-emerald-950 hover:bg-emerald-50`} name="status" type="submit" value="ditolak">
                          Tolak
                        </button>
                      </form>
                    ) : (
                      <span className={`inline-flex rounded-full px-3 py-1 text-xs font-semibold ${badges[p.status] ?? badges[PENDING]}`}>
                        {p.status}
                      </span>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </Section>

        <Section id="nasabah" title="Nasabah" note="Rekap berat setoran dan saldo. Nama nasabah dapat diubah.">
          <table className="w-full min-w-[30rem] text-left text-sm">
            <thead className={head}>
              <tr>
                <th className={headCell} scope="col">Nama</th>
                <th className={headCell} scope="col">Total setoran</th>
                <th className={headCell} scope="col">Saldo</th>
              </tr>
            </thead>
            <tbody>
              {nasabah.length === 0 && (
                <tr><td className={`${cell} text-slate-500`} colSpan={3}>Belum ada nasabah.</td></tr>
              )}
              {nasabah.map((n, i) => (
                <tr className={i % 2 === 0 ? "bg-white" : "bg-[#fbfcf9]"} key={n.id}>
                  <td className={cell}>
                    <form action={updateNasabah} className="flex gap-2">
                      <input name="id" type="hidden" value={n.id} />
                      <input aria-label={`Nama ${n.nama}`} className={`${input} w-44`} defaultValue={n.nama} name="nama" required />
                      <button className={`${btn} border border-emerald-900/15 bg-white text-emerald-950 hover:bg-emerald-50`} type="submit">
                        Simpan
                      </button>
                    </form>
                  </td>
                  <td className={`${cell} text-slate-600`}>{kilo(beratPerNasabah[n.id])}</td>
                  <td className={`${cell} font-semibold text-emerald-800`}>{rupiah(n.saldo)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </Section>

        <div className="grid gap-6 xl:grid-cols-2">
          <Section id="jenis-sampah" title="Jenis sampah" note="Jenis material yang diterima bank sampah.">
            <table className="w-full min-w-[20rem] text-left text-sm">
              <thead className={head}>
                <tr>
                  <th className={headCell} scope="col">Nama</th>
                  <th className={headCell} scope="col">Satuan</th>
                  <th className={headCell} scope="col">Status</th>
                </tr>
              </thead>
              <tbody>
                {jenisRes.data.map((j) => (
                  <tr className="border-b border-emerald-950/5" key={j.id}>
                    <td className={`${cell} font-medium text-emerald-950`}>{j.nama_sampah}</td>
                    <td className={`${cell} text-slate-600`}>{j.satuan}</td>
                    <td className={cell}>
                      <span className={`inline-flex rounded-full px-3 py-1 text-xs font-semibold ${j.is_active ? "bg-emerald-50 text-emerald-800" : "bg-slate-100 text-slate-600"}`}>
                        {j.is_active ? "Aktif" : "Nonaktif"}
                      </span>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
            <form action={addWasteType} className="flex flex-wrap gap-2 px-5 py-4 sm:px-6">
              <input className={`${input} w-44`} name="nama" placeholder="Nama jenis sampah" required />
              <input className={`${input} w-32`} min="0" name="harga" placeholder="Harga / kg" required step="100" type="number" />
              <button className={`${btn} bg-emerald-800 text-white hover:bg-emerald-900`} type="submit">Tambah</button>
            </form>
          </Section>

          <Section id="harga" title="Harga sampah" note="Ubah harga per kg, lalu simpan.">
            <table className="w-full min-w-[20rem] text-left text-sm">
              <thead className={head}>
                <tr>
                  <th className={headCell} scope="col">Jenis</th>
                  <th className={headCell} scope="col">Harga / kg</th>
                </tr>
              </thead>
              <tbody>
                {jenisRes.data.map((j) => (
                  <tr className="border-b border-emerald-950/5" key={j.id}>
                    <td className={`${cell} font-medium text-emerald-950`}>{j.nama_sampah}</td>
                    <td className={cell}>
                      <form action={updatePrice} className="flex gap-2">
                        <input name="id" type="hidden" value={j.id} />
                        <input aria-label={`Harga ${j.nama_sampah}`} className={`${input} w-28`} defaultValue={j.harga_per_kg} min="0" name="harga" step="100" type="number" />
                        <button className={`${btn} border border-emerald-900/15 bg-white text-emerald-950 hover:bg-emerald-50`} type="submit">
                          Simpan
                        </button>
                      </form>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </Section>
        </div>
        <Section id="laporan" title="Laporan keseluruhan" note="Rekap setoran dan penarikan yang disetujui per bulan.">
          <table className="w-full min-w-[34rem] text-left text-sm">
            <thead className={head}>
              <tr>
                <th className={headCell} scope="col">Bulan</th>
                <th className={headCell} scope="col">Setoran</th>
                <th className={headCell} scope="col">Berat</th>
                <th className={headCell} scope="col">Nilai setoran</th>
                <th className={headCell} scope="col">Penarikan disetujui</th>
              </tr>
            </thead>
            <tbody>
              {report.length === 0 && (
                <tr><td className={`${cell} text-slate-500`} colSpan={5}>Belum ada data untuk dilaporkan.</td></tr>
              )}
              {report.map((m) => (
                <tr className="border-b border-emerald-950/5" key={m.key}>
                  <td className={`${cell} font-medium text-emerald-950`}>{namaBulan(m.key)}</td>
                  <td className={`${cell} text-slate-600`}>{m.setoran}</td>
                  <td className={`${cell} text-slate-600`}>{kilo(m.berat)}</td>
                  <td className={`${cell} text-slate-600`}>{rupiah(m.nilai)}</td>
                  <td className={`${cell} text-slate-600`}>{rupiah(m.ditarik)}</td>
                </tr>
              ))}
            </tbody>
            {report.length > 0 && (
              <tfoot className="bg-emerald-50 text-emerald-950">
                <tr className="font-semibold">
                  <td className={cell}>Total</td>
                  <td className={cell}>{sum("setoran")}</td>
                  <td className={cell}>{kilo(sum("berat"))}</td>
                  <td className={cell}>{rupiah(sum("nilai"))}</td>
                  <td className={cell}>{rupiah(sum("ditarik"))}</td>
                </tr>
              </tfoot>
            )}
          </table>
        </Section>
      </main>
    </div>
  );
}