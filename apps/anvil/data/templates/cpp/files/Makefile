build:
	cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Debug
	cmake --build build
run: build
	./build/{{ident}}
test: build
	ctest --test-dir build --output-on-failure
fmt:
	clang-format -i src/* tests/*
debug: build
	gdb ./build/{{ident}}
