run:
	PYTHONPATH=src uv run python -m {{ident}}
test:
	uv run pytest
fmt:
	uv run ruff format .
	uv run ruff check --fix .
debug:
	PYTHONPATH=src uv run python -m pdb -m {{ident}}
