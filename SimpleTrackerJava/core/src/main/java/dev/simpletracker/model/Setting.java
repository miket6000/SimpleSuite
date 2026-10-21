package dev.simpletracker.model;

/** A single device setting that can be read/written over serial. */
public final class Setting {
    private final String commandChar;
    private final String title;
    private final String hint;
    private final boolean configurable;
    private final java.util.Map<String, Integer> options;
    private int value;
    private Integer initialValue;

    public Setting(String commandChar, String title, int value,
                   Integer initialValue, java.util.Map<String, Integer> options,
                   boolean configurable, String hint) {
        this.commandChar = commandChar;
        this.title = title;
        this.value = value;
        this.initialValue = initialValue;
        this.options = options;
        this.configurable = configurable;
        this.hint = hint;
    }

    public String commandChar() { return commandChar; }
    public String title() { return title; }
    public String hint() { return hint; }
    public boolean configurable() { return configurable; }
    public java.util.Map<String, Integer> options() { return options; }
    public boolean hasOptions() { return options != null; }
    public int value() { return value; }
    public void setValue(int value) { this.value = value; }
    public Integer initialValue() { return initialValue; }
    public void setInitialValue(Integer initialValue) { this.initialValue = initialValue; }

    public boolean modified() {
        return initialValue != null && value != initialValue;
    }

    @Override
    public String toString() {
        return title + " (" + commandChar + "): " + value;
    }
}