import { q } from "@/lib/db";
import { Empty } from "@/components/Filters";

export const dynamic = "force-dynamic";
const LABEL: Record<string, string> = { sync_lag_minutes: "Độ trễ nạp dữ liệu (phút)", unprocessed_raw_events: "Event thô chưa xử lý", rejected_events_24h: "Event bị từ chối (24 giờ)", alerts_24h: "Cảnh báo (24 giờ)" };

export default async function Health() {
  const rows = await q<{ metric: string; value: string }>("select metric, value from dash.v_pipeline_health order by metric");
  return (
    <>
      <h1>Sức khỏe dữ liệu</h1>
      <p className="sub">Mục tiêu: độ trễ dưới 15 phút ở 95% thời gian.</p>
      {rows.length === 0 ? <Empty>Chưa có số liệu.</Empty> : (
        <div className="wrap"><table>
          <thead><tr><th>Chỉ số</th><th>Giá trị</th></tr></thead>
          <tbody>{rows.map((r) => <tr key={r.metric}><td>{LABEL[r.metric] ?? r.metric.replace("last_run_status:", "Lần chạy gần nhất · ")}</td><td>{r.value}</td></tr>)}</tbody>
        </table></div>
      )}
    </>
  );
}
