// Seeds the throwaway office store with data big enough to be real.
// Usage: node seed-office.mjs <dataDir> [clients] [cases] [sessions]
import fs from 'node:fs';
import path from 'node:path';

const dataDir = process.argv[2] || process.env.LEGALAI_DATA_DIR;
const nClients = Number(process.argv[3] || 300);
const nCases = Number(process.argv[4] || 400);
const nSessions = Number(process.argv[5] || 250);
if (!dataDir) { console.error('dataDir required'); process.exit(1); }
fs.mkdirSync(dataDir, { recursive: true });
const storePath = path.join(dataDir, '.office_sync_db.json');

const now = Date.now();
const courts = ['محكمة بلقاس الجزئية', 'محكمة المنصورة الابتدائية', 'محكمة استئناف المنصورة', 'محكمة الجنايات', 'مجلس الدولة'];
const subjects = ['مدني', 'عقاري', 'أسرة', 'تجاري', 'تنفيذ', 'إداري', 'جنائي'];
const first = ['أحمد', 'محمود', 'مصطفى', 'سعيد', 'خالد', 'هشام', 'عبد الله', 'يوسف', 'إبراهيم', 'طارق', 'منى', 'سارة', 'هدى', 'نادية', 'فاطمة'];
const last = ['عبد العاطي', 'الشربيني', 'المرسي', 'الجندي', 'الشامي', 'البدري', 'عوض', 'سليم', 'فهمي', 'قنديل'];
const pick = (a, i) => a[i % a.length];

const clients = [];
for (let i = 0; i < nClients; i++) {
  clients.push({
    id: `cli_test_${i + 1}`,
    name: `${pick(first, i)} ${pick(last, i * 3 + 1)}`,
    phone: `010${String(10000000 + i).slice(-8)}`,
    national: `2${String(90000000000000 + i)}`,
    opponent_name: `${pick(first, i + 5)} ${pick(last, i + 2)}`,
    address: `بلقاس - شارع ${i + 1}`,
    status: 'active',
    notes: `عميل تجريبي رقم ${i + 1}`,
    updatedAt: now - (i % 50) * 60000,
  });
}

const cases = [];
for (let i = 0; i < nCases; i++) {
  const c = clients[i % clients.length];
  cases.push({
    id: `case_test_${i + 1}`,
    clientId: c.id,
    client_id: c.id,
    client: c.name,
    client_name: c.name,
    opp: `${pick(first, i + 7)} ${pick(last, i + 4)}`,
    opponent_name: `${pick(first, i + 7)} ${pick(last, i + 4)}`,
    court: pick(courts, i),
    court_name: pick(courts, i),
    sub: pick(subjects, i),
    case_number: String(1000 + i),
    no: String(1000 + i),
    year: String(2024 + (i % 3)),
    status: 'متداولة',
    next_session_date: new Date(now + ((i % 30) + 1) * 86400000).toISOString().slice(0, 10),
    notes: `قضية تجريبية رقم ${i + 1}`,
    updatedAt: now - (i % 40) * 60000,
  });
}

const sessions = [];
for (let i = 0; i < nSessions; i++) {
  const k = cases[i % cases.length];
  sessions.push({
    id: `sess_test_${i + 1}`,
    caseId: k.id,
    case_id: k.id,
    caseNumber: k.case_number,
    client: k.client,
    court: k.court,
    date: new Date(now + ((i % 60) + 1) * 86400000).toISOString().slice(0, 10),
    purpose: 'مرافعة',
    notes: `جلسة تجريبية ${i + 1}`,
    updatedAt: now - (i % 30) * 60000,
  });
}

const store = {
  officeId: 'office_runner_test',
  officeName: 'مكتب الاختبار (بيانات وهمية)',
  clients,
  cases,
  sessions,
  hearings: [],
  documents: [],
  executions: [],
  borrowings: [],
  notes: [],
  audio_notes: [],
  archive: [],
  financeTransactions: [],
  lawyerDevices: [],
  pendingApprovals: [],
  auditLog: [],
  tombstones: {},
  meshConfig: { meshIp: '', port: 5050, bindMode: 'all', requireApproval: true, allowNewPairing: true, autoBackupHours: 6, lastAutoBackupAt: null, officeName: 'مكتب الاختبار (بيانات وهمية)' },
};
fs.writeFileSync(storePath, JSON.stringify(store));
console.log(`seeded ${clients.length} clients, ${cases.length} cases, ${sessions.length} sessions into ${storePath}`);
