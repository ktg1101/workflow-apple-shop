import { q, parseSource } from "@/lib/db";
import { fmtNum, pct } from "@/lib/format";
import { SourceFilter, Empty } from "@/components/Filters";

export const dynamic = "force-dynamic";
type Row = { category: string; views: string; clicks: string; add_to_carts: string };

export default async function Categories({ searchParams }: { searchParams: Promise<{ src?: string }> }) {
  const src = parseSource((await searchParams).src);
  const rows = await q<Row>(
    `select category, sum(views) views, sum(clicks) clicks, sum(add_to_carts) add_to_carts
     from dash.v_top_categories where $1 = 'all' or traffic_source = $1 group by category order by sum(views) + sum(clicks) desc`, [src]);
  return (
    <>
      <h1>Danh mục được chú ý (30 ngày)</h1>
      <p className="sub">Tính từ các event sản phẩm đã gắn danh mục.</p>
      <SourceFilter base="/categories" current={src} />
      {rows.length === 0 ? <Empty>Chưa có dữ liệu danh mục.</Empty> : (
        <div className="wrap"><table>
          <thead><tr><th>Danh mục</th><th className="n">Xem</th><th className="n">Click</th><th className="n">Thêm giỏ</th><th className="n">Giỏ / xem</th></tr></thead>
          <tbody>{rows.map((r) => (
            <tr key={r.category}><td>{r.category}</td><td className="n">{fmtNum(r.views)}</td><td className="n">{fmtNum(r.clicks)}</td><td className="n">{fmtNum(r.add_to_carts)}</td><td className="n">{pct(Number(r.add_to_carts), Number(r.views))}</td></tr>
          ))}</tbody>
        </table></div>
      )}
    </>
  );
}
