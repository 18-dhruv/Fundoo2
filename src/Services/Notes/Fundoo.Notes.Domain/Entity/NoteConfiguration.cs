namespace Fundoo.Notes.Domain.Entity
{
    // Display/state settings of a note. A Note HAS-A NoteConfiguration (composition).
    // It has no identity of its own: it is stored in the same row of the notes table.
    public class NoteConfiguration
    {
        public string? Color { get; set; }
        public bool IsPinned { get; set; }
        public bool IsArchived { get; set; }
        public bool IsTrashed { get; set; }
    }
}
