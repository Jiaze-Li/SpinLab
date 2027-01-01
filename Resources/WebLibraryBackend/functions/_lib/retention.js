// Retention compaction for terminal operations.
// Unresolved operations (accepted, held) and rejected operations are never auto-compacted.
// Compacted terminal rows retain operation_id, operation_hash, and terminal status permanently.

export async function compactTerminalOperations(db, olderThanIso) {
  const now = new Date().toISOString();
  const result = await db
    .prepare(
      `UPDATE pending_operations
       SET payload_json = '{}',
           receipt_json = CASE
             WHEN receipt_json IS NULL THEN NULL
             ELSE json_object(
               'compacted', json('true'),
               'reason_code', json_extract(receipt_json, '$.reason_code'),
               'applied_at', json_extract(receipt_json, '$.applied_at')
             )
           END,
           compacted_at = COALESCE(compacted_at, ?1),
           updated_at = ?1
       WHERE status IN ('applied', 'discarded')
         AND compacted_at IS NULL
         AND updated_at < ?2
         AND (kind <> 'researchPlanSet' OR status <> 'applied' OR EXISTS (
           SELECT 1 FROM pending_operations AS newer
           WHERE newer.target_library_id = pending_operations.target_library_id
             AND newer.kind = 'researchPlanSet' AND newer.status = 'applied'
             AND newer.compacted_at IS NULL
             AND CAST(json_extract(newer.payload_json, '$.baseline.revision') AS INTEGER)
               > CAST(json_extract(pending_operations.payload_json, '$.baseline.revision') AS INTEGER)
         ))`,
    )
    .bind(now, olderThanIso)
    .run();
  return Number(result.meta?.changes ?? 0);
}
