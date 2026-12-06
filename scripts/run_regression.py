import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common as C
import stages as S

if __name__ == '__main__':
    C.ensure_dirs()
    res = S.run_stages(S.REGRESSION)
    sys.exit(S.print_summary('REGRESSION SUMMARY', res, os.path.join(C.REPORTS, 'regression.json')))
