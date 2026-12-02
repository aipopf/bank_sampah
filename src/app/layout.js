import "./globals.css";

export const metadata = {
  title: "USAMPAH",
  description:
    "Mulai kebiasaan mengelola sampah dengan lebih bijak bersama USAMPAH.",
  icons: {
    icon: "/logo.png",
    apple: "/logo.png",
  },
};

export default function RootLayout({ children }) {
  return (
    <html lang="id" className="h-full antialiased">
      <body className="flex min-h-full flex-col">{children}</body>
    </html>
  );
}
