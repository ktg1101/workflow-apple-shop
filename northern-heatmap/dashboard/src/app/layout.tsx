import "./globals.css";
import Link from "next/link";
import type { Metadata } from "next";

export const metadata: Metadata = { title: "Northern heatmap dashboard", robots: { index: false, follow: false } };

const links = [["/", "Tổng quan"], ["/events", "Luồng event"], ["/products", "Sản phẩm"], ["/categories", "Danh mục"], ["/heatmap", "Heatmap"], ["/health", "Sức khỏe dữ liệu"]];

export default function RootLayout({ children }: { children: React.ReactNode }) {
  return (
    <html lang="vi">
      <body>
        <header><nav>{links.map(([h, t]) => <Link key={h} href={h}>{t}</Link>)}</nav></header>
        <main>{children}</main>
      </body>
    </html>
  );
}
