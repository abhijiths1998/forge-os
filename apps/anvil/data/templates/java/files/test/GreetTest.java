public class GreetTest {
    public static void main(String[] args) {
        if (!Greet.greet("you").equals("Hello, you!")) {
            throw new AssertionError("greet");
        }
        System.out.println("ok");
    }
}
