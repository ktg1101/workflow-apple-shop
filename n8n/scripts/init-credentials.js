// Builds an n8n credentials file for the Supabase Postgres connection from environment
// variables, so the password never lives in a committed JSON file.
// Run by the `n8n-import` container right before `n8n import:credentials`.
const fs = require('fs');

const need = ['SUPABASE_DB_HOST', 'SUPABASE_DB_USER', 'SUPABASE_DB_PASSWORD'];
const missing = need.filter((k) => !process.env[k]);
if (missing.length) {
  console.error('Missing required env vars: ' + missing.join(', '));
  process.exit(1);
}

const credentials = [
  {
    id: 'supabasePg01',                 // referenced by the Postgres nodes in the workflows
    name: 'Supabase Postgres',
    type: 'postgres',
    data: {
      host: process.env.SUPABASE_DB_HOST,
      port: Number(process.env.SUPABASE_DB_PORT || 5432),
      database: process.env.SUPABASE_DB_NAME || 'postgres',
      user: process.env.SUPABASE_DB_USER,
      password: process.env.SUPABASE_DB_PASSWORD,
      maxConnections: 10,
      ssl: 'require',
      // Supabase's pooler certificate chain is not in the container trust store.
      // Traffic is still encrypted; set to false if you mount Supabase's CA certificate.
      allowUnauthorizedCerts: true,
    },
  },
];

fs.writeFileSync('/tmp/credentials.json', JSON.stringify(credentials));
console.log('Wrote credential "Supabase Postgres" for ' + process.env.SUPABASE_DB_USER + '@' + process.env.SUPABASE_DB_HOST);
