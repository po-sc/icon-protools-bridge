#!/usr/bin/env python3
"""seltest.py <имя дорожки> — выделить дорожку через PTSL (для тестов моста)."""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ptslmini
c = ptslmini.Client(); c.connect(); print(c.select(sys.argv[1:]))
