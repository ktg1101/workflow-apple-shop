import { q, parseSource } from "@/lib/db";
import { fmtTime } from "@/lib/format";
import { SourceFilter, Tag, Empty } from "@/components/Filters";

export const dynamic = "force-dynamic";
type Row = { occurred_at: string; event_name: string; traffic_source: string; page_path: string | null; product_id: string | null; list_name: string | null };

export default async function Events({ searchParams }: { searchParams: Promise<{ src?: string }> }) {
  const src = parseSource((await searchParams).src);
  const rows = await q<Row>("select occurred_at, event_name, traffic_source, page_path, product_id, list_name from dash.v_recent_events where $1 = 'all' or traffic_source = $1 limit 50", [src]);
  return (
    <>
      <h1>Luồng event</h1>
      <p className="sub">50 event gần nhất. Tải lại trang để làm mới. Dữ liệu trễ tối đa khoảng 15 phút.</p>
      <SourceFilter base="/events" current={src} />
      {rows.length === 0 ? <Empty>Chưa có event.</Empty> : (
        <div className="wrap"><table>
          <thead><tr><th>Thời điểm (giờ VN)</th><th>Event</th><th>Trang</th><th>Sản phẩm</th><th>Danh sách</th><th>Nguồn</th></tr></thead>
          <tbody>{rows.map((r, i) => (
            <tr key={i}><td>{fmtTime(r.occurred_at)}</td><td>{r.event_name}</td><td>{r.page_path ?? "—"}</td><td>{r.product_id ?? "—"}</td><td>{r.list_name ?? "—"}</td><td><Tag s={r.traffic_source} /></td></tr>
          ))}</tbody>
        </table></div>
      )}
    </>
  );
}
