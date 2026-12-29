// Đọc file Excel / CSV của J&T. File này chạy được cả trong trang lẫn trong luồng phụ (Web Worker),
// để trang không bị đứng khi đọc file lớn.
// Trả về [{ sn: tên sheet, aoa: các dòng }]. File nhiều sheet: chỉ giữ sheet có cột mã vận đơn, bỏ bảng tra cứu đặt bên cạnh.
function sheetsOf(XLSX, buf, csv) {
  const wb = csv ? XLSX.read(new TextDecoder("utf-8").decode(buf).replace(/^\ufeff/, ""), { type: "string", raw: true })
    : XLSX.read(new Uint8Array(buf), { type: "array", cellDates: true, dense: true, cellFormula: false, cellHTML: false, cellText: false });
  const many = wb.SheetNames.length > 1;
  return wb.SheetNames.map((sn) => {
    let aoa = XLSX.utils.sheet_to_json(wb.Sheets[sn], { header: 1, defval: "" }); wb.Sheets[sn] = null;
    if (many) {
      const re = /waybill|vận đơn|van don|tracking|awb/i, h = aoa.findIndex((r) => r.some((c) => re.test(String(c)))); if (h < 0) return null;
      const wbc = aoa[h].findIndex((c) => re.test(String(c))), gap = aoa[h].findIndex((c, i) => i > wbc && String(c).trim() === "");
      if (gap > 0) aoa = aoa.map((r) => r.slice(0, gap));
      aoa = aoa.filter((r, i) => i <= h || r.some((c) => c !== "" && c != null));
    }
    return { sn, aoa };
  }).filter(Boolean);
}
if (typeof importScripts === "function") {
  importScripts("https://cdnjs.cloudflare.com/ajax/libs/xlsx/0.18.5/xlsx.full.min.js");
  onmessage = (e) => { try { postMessage({ ok: sheetsOf(XLSX, e.data.buf, e.data.csv) }); } catch (x) { postMessage({ err: String(x && x.message || x) }); } };
}
