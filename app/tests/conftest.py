import sys
from pathlib import Path

# Make the app module importable regardless of where pytest is invoked from.
# Tests must still run with app/ as cwd (StaticFiles resolves "static" relatively).
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
