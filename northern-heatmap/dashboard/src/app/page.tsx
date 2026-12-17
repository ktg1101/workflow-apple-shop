import { q, parseSource, SOURCE_LABEL } from "@/lib/db";
import { fmtNum, fmtTime, pct } from "@/lib/format";
import { SourceFilter, Tag, Empty } from "@/components/Filters";

export const dynamic = "force-dynamic";
type Row = { traffic_source: string; events_7d: string; pageviews_7d: string; sessions_7d: string; visitors_7d: string; product_views_7d: string; add_to_cart_7d: string; last_event_at: string };

export default async function Overview({ searchParams }: { searchParams: Promise<{ src?: string }> }) {
  const src = parseSource((await searchParams).src);
  const rows = await q<Row>("select * from dash.v_overview where $1 = 'all' or traffic_source = $1 order by traffic_source", [src]);
  const sum = (k: keyof Row) => rows.reduce((a, r) => a + Number(r[k]), 0);
  const last = rows.map((r) => r.last_event_at).sort().at(-1);
  return (
    <>
      <h1>Tổng quan 7 ngày qua</h1>
      <p className="sub">Nguồn: {SOURCE_LABEL[src]} · Dữ liệu mới nhất: {fmtTime(last)} · Trễ tối đa khoảng 15 phút</p>
      <SourceFilter base="/" current={src} />
      {rows.length === 0 ? <Empty>Chưa có event nào trong 7 ngày qua cho nguồn này.</Empty> : (
        <>
          <div className="cards">
            <div className="card"><b>{fmtNum(sum("events_7d"))}</b><span>Event</span></div>
            <div className="card"><b>{fmtNum(sum("pageviews_7d"))}</b><span>Lượt xem trang</span></div>
            <div className="card"><b>{fmtNum(sum("visitors_7d"))}</b><span>Người xem (cộng theo nguồn)</span></div>
            <div className="card"><b>{fmtNum(sum("sessions_7d"))}</b><span>Phiên</span></div>
            <div className="card"><b>{fmtNum(sum("product_views_7d"))}</b><span>Xem sản phẩm</span></div>
            <div className="card"><b>{fmtNum(sum("add_to_cart_7d"))}</b><span>Thêm vào giỏ ({pct(sum("add_to_cart_7d"), sum("product_views_7d"))} trên lượt xem)</span></div>
          </div>
          <div className="wrap"><table>
            <thead><tr><th>Nguồn</th><th className="n">Event</th><th className="n">Pageview</th><th className="n">Phiên</th><th className="n">Xem SP</th><th className="n">Thêm giỏ</th><th>Event gần nhất</th></tr></thead>
            <tbody>{rows.map((r) => (
              <tr key={r.traffic_source}><td><Tag s={r.traffic_source} /></td><td className="n">{fmtNum(r.events_7d)}</td><td className="n">{fmtNum(r.pageviews_7d)}</td><td className="n">{fmtNum(r.sessions_7d)}</td><td className="n">{fmtNum(r.product_views_7d)}</td><td className="n">{fmtNum(r.add_to_cart_7d)}</td><td>{fmtTime(r.last_event_at)}</td></tr>
            ))}</tbody>
          </table></div>
        </>
      )}
    </>
  );
}
