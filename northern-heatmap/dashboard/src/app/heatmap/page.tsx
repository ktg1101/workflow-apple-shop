import Link from "next/link";
import { q } from "@/lib/db";
import { fmtNum } from "@/lib/format";
import { Empty } from "@/components/Filters";

export const dynamic = "force-dynamic";
type Cell = { grid_x: number; grid_y: number; n: string };

export default async function Heatmap({ searchParams }: { searchParams: Promise<{ page?: string; dev?: string }> }) {
  const sp = await searchParams;
  const pages = (await q<{ page_path: string; total: string }>("select page_path, sum(interaction_count) total from dash.v_heatmap_grid where interaction_type = 'click' group by 1 order by 2 desc limit 30")).map((p) => p.page_path);
  const devices = (await q<{ device_type: string }>("select distinct device_type from dash.v_heatmap_grid where device_type is not null order by 1")).map((d) => d.device_type);
  const page = pages.includes(sp.page ?? "") ? sp.page! : pages[0];
  const dev = devices.includes(sp.dev ?? "") ? sp.dev! : devices[0];
  const cells = page && dev
    ? await q<Cell>("select grid_x, grid_y, sum(interaction_count) n from dash.v_heatmap_grid where interaction_type = 'click' and page_path = $1 and device_type = $2 group by 1,2", [page, dev])
    : [];
  const max = Math.max(1, ...cells.map((c) => Number(c.n)));
  const total = cells.reduce((a, c) => a + Number(c.n), 0);
  return (
    <>
      <h1>Heatmap click (30 ngày)</h1>
      <p className="note">Heatmap là mật độ click, không phải ý định mua. Một vùng nhiều click chưa chắc là vùng khách muốn mua.</p>
      <div className="filters">
        {pages.map((p) => <Link key={p} href={`/heatmap?page=${encodeURIComponent(p)}&dev=${dev ?? ""}`} aria-current={p === page}>{p}</Link>)}
      </div>
      <div className="filters">
        {devices.map((d) => <Link key={d} href={`/heatmap?page=${encodeURIComponent(page ?? "")}&dev=${d}`} aria-current={d === dev}>{d}</Link>)}
      </div>
      {cells.length === 0 ? <Empty>Chưa có click nào cho trang và thiết bị này.</Empty> : (
        <>
          <p className="sub">{fmtNum(total)} click · ô đậm nhất có {fmtNum(max)} click · lưới 100×100 theo tỉ lệ trang (trái→phải, trên→dưới)</p>
          <svg viewBox="0 0 100 100" role="img" aria-label="Bản đồ nhiệt click" style={{ width: "100%", maxWidth: 520, background: "var(--card)", border: "1px solid var(--line)", borderRadius: 8 }}>
            {cells.map((c) => (
              <rect key={`${c.grid_x}-${c.grid_y}`} x={c.grid_x} y={c.grid_y} width="1" height="1" fill="var(--c-playwright)" opacity={0.15 + 0.85 * (Math.log(1 + Number(c.n)) / Math.log(1 + max))}>
                <title>{`${c.n} click`}</title>
              </rect>
            ))}
          </svg>
        </>
      )}
      <p className="note">Heatmap gốc có ảnh chụp trang nằm trong PostHog; bản này chỉ là mật độ theo lưới.</p>
    </>
  );
}
