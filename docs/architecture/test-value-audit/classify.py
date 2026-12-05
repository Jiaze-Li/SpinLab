#!/usr/bin/env python3
"""Group tests by file name (approximate) and flag source-text reads. Run from the repository root."""
import os, re, collections
def group(p):
    b = os.path.basename(p)
    if 'AFM/' in p: return 'AFM'
    if 'Assets/' in p: return 'Assets'
    if 'SampleWorkTracker/' in p: return 'SampleWorkTracker'
    if re.search(r'Plot|Workbench|Heatmap|RSM|AHE|ThreeOmega|IV|XY|Legend|Series|Controls|DualAxis|Chart|Fit|Pack|Render|Title|Overlay|Analysis', b): return 'Workbench/plot/analysis'
    if re.search(r'Library|Registry|Growth|Drawer|Sample|Native|Phone', b): return 'Library/registry'
    if re.search(r'Rules|Import|Inbox|Condition|Parser|Filename|Substrate', b): return 'Import/rules'
    return 'Other'
SOURCE = r'loadSource|workspaceSource|allProductionSwiftFiles|swiftFilesContaining|String\(contentsOf(File)?:.*\.swift|\.swift"|extractFunction'
root = 'Tests/SpinLabAppTests/'
out = 'docs/architecture/test-value-audit/'
order = [l.rstrip('\n').split('\t') for l in open(out + 'shuffled.tsv')]
def body(p, line):
    L = open(root + p).read().split('\n'); i = line - 1; d = 0; started = False
    for e in range(i, len(L)):
        d += L[e].count('{') - L[e].count('}'); started = started or '{' in L[e]
        if started and d <= 0: break
    return '\n'.join(L[i + 1:e + 1])
rows = [l.split('\t')[:4] for l in open(out + 'results.tsv').read().split('\n') if l]
with open(out + 'results.tsv', 'w') as f:
    f.write('\t'.join(rows[0][:4] + ['group', 'source_text']) + '\n')
    for r in rows[1:]:
        _, p, line, _ = order[int(r[0]) - 1]
        f.write('\t'.join(r + [group(p), 'yes' if re.search(SOURCE, body(p, int(line))) else 'no']) + '\n')
files = collections.Counter(p for _, p, _, _ in order if group(p) == 'Workbench/plot/analysis')
with open(out + 'c3-files.tsv', 'w') as f:
    f.write('file\tdeclarations\n')
    for p, n in sorted(files.items()): f.write(f'{p}\t{n}\n')
print('C3 files', len(files), 'declarations', sum(files.values()))
