build:
	javac -g -d out src/*.java test/*.java
run: build
	java -cp out Greet
test: build
	java -ea -cp out GreetTest
debug: build
	jdb -classpath out Greet
