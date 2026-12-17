import { q, parseSource } from "@/lib/db";
import { fmtNum, pct } from "@/lib/format";
import { SourceFilter, Empty } from "@/components/Filters";

export const dynamic = "force-dynamic";
type Row = { product_name: string; category: string; views: string; clicks: string; add_to_carts: string };

export default async function Products({ searchParams }: { searchParams: Promise<{ src?: string }> }) {
  const src = parseSource((await searchParams).src);
  const rows = await q<Row>(
    `select product_name, category, sum(views) views, sum(clicks) clicks, sum(add_to_carts) add_to_carts
     from dash.v_top_products where $1 = 'all' or traffic_source = $1
     group by product_name, category order by sum(views) + sum(clicks) desc, product_name`, [src]);
  return (
    <>
      <h1>Sản phẩm được chú ý (30 ngày)</h1>
      <p className="sub">Click là số lần bấm vào thẻ sản phẩm; xem là mở trang chi tiết.</p>
      <SourceFilter base="/products" current={src} />
      {rows.length === 0 ? <Empty>Chưa có dữ liệu sản phẩm. Event sản phẩm mới chỉ có sau khi bản cập nhật tracking của site được triển khai.</Empty> : (
        <div className="wrap"><table>
          <thead><tr><th>Sản phẩm</th><th>Danh mục</th><th className="n">Xem</th><th className="n">Click</th><th className="n">Thêm giỏ</th><th className="n">Giỏ / xem</th></tr></thead>
          <tbody>{rows.map((r) => (
            <tr key={r.product_name}><td>{r.product_name}</td><td>{r.category}</td><td className="n">{fmtNum(r.views)}</td><td className="n">{fmtNum(r.clicks)}</td><td className="n">{fmtNum(r.add_to_carts)}</td><td className="n">{pct(Number(r.add_to_carts), Number(r.views))}</td></tr>
          ))}</tbody>
        </table></div>
      )}
    </>
  );
}
