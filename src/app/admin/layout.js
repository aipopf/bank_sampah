import { Suspense } from "react";
import Loading from "@/components/ui/Loading";

export const metadata = { title: "Dashboard Admin | Bank Sampah Digital" };

export default function AdminLayout({ children }) {
  return (
    <Suspense fallback={<Loading label="Memuat dashboard administrator..." />}>
      {children}
    </Suspense>
  );
}