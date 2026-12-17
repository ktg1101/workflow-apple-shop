// Tạo file credential cho n8n từ biến môi trường, để mật khẩu/khóa không nằm trong file JSON được commit.
// Chạy bởi container `n8n-import` ngay trước `n8n import:credentials`.
const fs = require('fs');
const e = process.env;
const need = ['DTB_DB_HOST', 'DTB_N8N_USER', 'DTB_N8N_PASSWORD', 'POSTHOG_PERSONAL_API_KEY'];
const missing = need.filter((k) => !e[k]);
if (missing.length) { console.error('Thiếu biến môi trường: ' + missing.join(', ')); process.exit(1); }

const creds = [
  { id: 'dtbPg01', name: 'dtb-n8n-ingest', type: 'postgres', data: {
      host: e.DTB_DB_HOST, port: Number(e.DTB_DB_PORT || 5432), database: e.DTB_DB_NAME || 'postgres',
      user: e.DTB_N8N_USER, password: e.DTB_N8N_PASSWORD, maxConnections: 5,
      ssl: 'require', allowUnauthorizedCerts: true } },
  { id: 'posthogRead01', name: 'posthog-read', type: 'httpHeaderAuth', data: {
      name: 'Authorization', value: 'Bearer ' + e.POSTHOG_PERSONAL_API_KEY } },
];
if (e.SMTP_HOST && e.SMTP_USER && e.SMTP_PASSWORD) {
  creds.push({ id: 'nhmSmtp01', name: 'nhm-alert-smtp', type: 'smtp', data: {
      host: e.SMTP_HOST, port: Number(e.SMTP_PORT || 465), user: e.SMTP_USER, password: e.SMTP_PASSWORD,
      secure: String(e.SMTP_SECURE || 'true') === 'true' } });
} else {
  console.log('Không có SMTP_* — bỏ qua credential email (WF-05 sẽ không gửi được thư).');
}
fs.writeFileSync('/tmp/credentials.json', JSON.stringify(creds));
console.log('Đã tạo credential: ' + creds.map((c) => c.name).join(', '));
