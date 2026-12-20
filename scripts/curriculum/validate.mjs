#!/usr/bin/env node
import fs from "node:fs";
import path from "node:path";

const input = process.argv[2];
if (!input) {
  console.error("Usage: node scripts/curriculum/validate.mjs <curriculum.csv>");
  process.exit(2);
}

function parseCsv(text) {
  const rows=[]; let row=[], cell="", quoted=false;
  for (let i=0;i<text.length;i++) {
    const c=text[i], n=text[i+1];
    if (quoted) {
      if (c === '"' && n === '"') { cell+='"'; i++; }
      else if (c === '"') quoted=false;
      else cell+=c;
    } else if (c === '"') quoted=true;
    else if (c === ",") { row.push(cell); cell=""; }
    else if (c === "\n") { row.push(cell.replace(/\r$/, "")); if (row.some(v=>v.trim())) rows.push(row); row=[]; cell=""; }
    else cell+=c;
  }
  if (quoted) throw new Error("CSV contains an unclosed quoted field.");
  if (cell.length || row.length) { row.push(cell.replace(/\r$/, "")); if (row.some(v=>v.trim())) rows.push(row); }
  if (!rows.length) throw new Error("CSV is empty.");
  const headers=rows.shift().map(h=>h.trim());
  if (new Set(headers).size !== headers.length) throw new Error("CSV has duplicate column names.");
  return rows.map((r,i)=>Object.fromEntries(headers.map((h,j)=>[h,(r[j]??"").trim()])));
}
const required=["qualification_code","qualification_name","college_name","module_code","module_name","selection_type","source_url","source_checked","verification_status"];
const file=path.resolve(input);
const rows=parseCsv(fs.readFileSync(file,"utf8"));
const errors=[], warnings=[];
if (!rows.length) errors.push("CSV contains headers but no curriculum data rows.");
const seen=new Set();
const modules=new Map();
const groups=new Map();
const officialHost = host => host==="unisa.ac.za" || host.endsWith(".unisa.ac.za");
const q = v => "'" + String(v).replaceAll("'","''") + "'";
const num = (v,label,line,allowBlank=false) => {
  if (!v && allowBlank) return "NULL";
  if (!/^\d+$/.test(v)) { errors.push(`Row ${line}: ${label} must be a whole number.`); return "NULL"; }
  return String(Number(v));
};
for (const [i,r] of rows.entries()) {
  const line=i+2;
  for (const k of required) if (!r[k]) errors.push(`Row ${line}: missing ${k}.`);
  if (!r.qualification_code || !r.qualification_name || !r.college_name || !r.module_code) continue;
  if (!["compulsory","elective"].includes(r.selection_type)) errors.push(`Row ${line}: selection_type must be compulsory or elective.`);
  for (const field of ["academic_year","study_level","group_select_count"]) if (r[field] && !/^[0-9]+$/.test(r[field])) errors.push(`Row ${line}: ${field} must be a whole number.`);
  if (!["yes","no"].includes(r.source_checked)) errors.push(`Row ${line}: source_checked must be yes or no.`);
  if (!["verified","pending_review"].includes(r.verification_status)) errors.push(`Row ${line}: verification_status must be verified or pending_review.`);
  let host="";
  try { host=new URL(r.source_url).hostname.toLowerCase(); } catch {}
  if (!host) errors.push(`Row ${line}: source_url must be a valid absolute URL.`);
  if (r.verification_status==="verified" && (r.source_checked!=="yes" || !officialHost(host))) errors.push(`Row ${line}: verified rows require source_checked=yes and an official unisa.ac.za URL.`);
  if (r.source_checked==="no" && r.verification_status==="verified") errors.push(`Row ${line}: unchecked source cannot be verified.`);
  const key=[r.qualification_code,r.qualification_name,r.college_name,r.stream_code,r.module_code].join("|").toLowerCase();
  if (seen.has(key)) errors.push(`Row ${line}: duplicate qualification/module relationship.`);
  seen.add(key);
  if (r.module_code) {
    if (modules.has(r.module_code) && modules.get(r.module_code)!==r.module_name) errors.push(`Row ${line}: module code ${r.module_code} has conflicting names.`);
    modules.set(r.module_code,r.module_name);
  }
  if (r.selection_type==="compulsory" && (r.selection_group || r.group_select_count)) warnings.push(`Row ${line}: compulsory row has elective-group metadata; check this.`);
  if (r.selection_type==="elective") {
    if (!r.selection_group) warnings.push(`Row ${line}: elective has no selection_group; confirm whether it is an independent option.`);
    if (r.group_select_count && !/^\d+$/.test(r.group_select_count)) errors.push(`Row ${line}: group_select_count must be a whole number.`);
    if (r.selection_group) {
      const g=[r.qualification_code,r.qualification_name,r.college_name,r.stream_code,r.selection_group].join("|").toLowerCase();
      const count=Number(r.group_select_count||0);
      if (!groups.has(g)) groups.set(g,{count,lines:[]});
      const item=groups.get(g); item.lines.push(line);
      if (item.count!==count) errors.push(`Row ${line}: inconsistent group_select_count for ${r.selection_group}.`);
    }
  }
}
for (const [g,v] of groups) if (!v.count || v.count>v.lines.length) errors.push(`Elective group ${g}: choose-count must be between 1 and number of options (${v.lines.length}).`);

const report={input:file,rows:rows.length,uniqueModuleCodes:modules.size,qualificationIdentities:[...new Set(rows.map(r=>[r.qualification_code,r.qualification_name,r.college_name,r.stream_code].join("|")))].length,errors,warnings,valid:errors.length===0};
const stem=file.replace(/\.csv$/i,"");
fs.writeFileSync(stem+".report.json",JSON.stringify(report,null,2)+"\n");
if (errors.length) {
  console.error(JSON.stringify(report,null,2));
  console.error("No SQL generated because validation failed.");
  process.exit(1);
}
const moduleRows=[...modules.entries()].map(([code,name])=>`  (${q(code)}, ${q(name)})`).join(",\n");
const linkStatements=rows.map(r=>{
  const year=num(r.academic_year,"academic_year",rows.indexOf(r)+2,true);
  const level=num(r.study_level,"study_level",rows.indexOf(r)+2,true);
  const choose=num(r.group_select_count,"group_select_count",rows.indexOf(r)+2,true);
  const stream=r.stream_code ? q(r.stream_code) : "NULL";
  return `INSERT INTO public.qualification_modules
    (qualification_id,module_id,academic_year,study_level,selection_type,selection_group,group_select_count,source_url,verification_status)
  SELECT q.id,m.id,${year},${level},${q(r.selection_type)},${r.selection_group?q(r.selection_group):"NULL"},${choose},${q(r.source_url)},${q(r.verification_status)}
  FROM public.qualifications q
  JOIN public.colleges c ON c.id=q.college_id
  JOIN public.modules m ON m.module_code=${q(r.module_code)}
  WHERE q.is_active = true\n    AND q.qualification_code=${q(r.qualification_code)}
    AND q.qualification_name=${q(r.qualification_name)}
    AND c.college_name=${q(r.college_name)}
    AND q.stream_code IS NOT DISTINCT FROM ${stream}
    AND (SELECT count(*) FROM public.qualifications q2 JOIN public.colleges c2 ON c2.id=q2.college_id
      WHERE q2.is_active = true AND q2.qualification_code=${q(r.qualification_code)} AND q2.qualification_name=${q(r.qualification_name)}
      AND c2.college_name=${q(r.college_name)} AND q2.stream_code IS NOT DISTINCT FROM ${stream})=1
  ON CONFLICT (qualification_id,module_id) DO UPDATE SET
    academic_year=EXCLUDED.academic_year, study_level=EXCLUDED.study_level,
    selection_type=EXCLUDED.selection_type, selection_group=EXCLUDED.selection_group,
    group_select_count=EXCLUDED.group_select_count, source_url=EXCLUDED.source_url,
    verification_status=EXCLUDED.verification_status;`;
}).join("\n\n");
const sql=`-- Generated curriculum import. Review before running in Supabase.
-- Stage 1: add missing module catalogue records without overwriting existing names.
INSERT INTO public.modules (module_code,module_name)
VALUES
${moduleRows}
ON CONFLICT (module_code) DO NOTHING;

-- Stage 2: link modules to an exact, uniquely resolved qualification identity.
-- Unresolved or ambiguous qualifications produce no inserted row; check row counts afterwards.
${linkStatements}
`;
fs.writeFileSync(stem+".import.sql",sql);
console.log(JSON.stringify(report,null,2));
console.log(`Generated ${stem}.import.sql`);
