run:
	docker compose up --build
test:
	shellcheck app.sh
	test "$$(sh app.sh you)" = "Hello, you!"
fmt:
	shfmt -w app.sh
debug:
	sh -x app.sh
