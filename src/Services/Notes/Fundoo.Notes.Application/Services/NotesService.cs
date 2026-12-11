using Fundoo.Notes.Application.Interfaces;
using Fundoo.Notes.Domain.Entity;

namespace Fundoo.Notes.Application.Services
{
    public class NotesService : INotesService
    {
        private readonly INotesRepository _notesRepository;

        public NotesService(INotesRepository notesRepository)
        {
            _notesRepository = notesRepository;
        }

        public async Task<Note?> GetByIdAsync(Guid noteId, Guid userId,
            CancellationToken cancellationToken = default)
        {
            return await _notesRepository.GetByIdAsync(
                noteId, userId, cancellationToken);
        }

        public async Task<IReadOnlyList<Note>> GetAllAsync(Guid userId,
            CancellationToken cancellationToken = default)
        {
            return await _notesRepository.GetAllAsync(
                userId, cancellationToken);
        }

        public async Task<IReadOnlyList<Note>> GetActiveAsync(Guid userId,
            CancellationToken cancellationToken = default)
        {
            return await _notesRepository.GetActiveAsync(
                userId, cancellationToken);
        }

        public async Task<IReadOnlyList<Note>> GetArchivedAsync(Guid userId,
            CancellationToken cancellationToken = default)
        {
            return await _notesRepository.GetArchivedAsync(
                userId, cancellationToken);
        }

        public async Task<IReadOnlyList<Note>> GetTrashedAsync(Guid userId,
            CancellationToken cancellationToken = default)
        {
            return await _notesRepository.GetTrashedAsync(
                userId, cancellationToken);
        }

        public async Task<Note> CreateAsync(Note note,
            CancellationToken cancellationToken = default)
        {
            ValidateTitle(note.Title);

            // A newly created note starts as active.
            note.Configuration.IsArchived = false;
            note.Configuration.IsTrashed = false;

            return await _notesRepository.CreateAsync(
                note, cancellationToken);
        }

        public async Task<bool> UpdateAsync(Note note,
            CancellationToken cancellationToken = default)
        {
            ValidateTitle(note.Title);

            // Verify that the note belongs to the caller.
            var existingNote = await _notesRepository.GetByIdAsync(
                note.Id, note.UserId, cancellationToken);

            if (existingNote is null)
                return false;

            // Do not allow normal editing of trashed notes.
            if (existingNote.Configuration.IsTrashed)
                return false;

            // Update only editable fields.
            existingNote.Title = note.Title.Trim();
            existingNote.Content = note.Content;
            existingNote.Configuration.Color = note.Configuration.Color;
            existingNote.Configuration.IsPinned = note.Configuration.IsPinned;

            return await _notesRepository.UpdateAsync(
                existingNote, cancellationToken);
        }

        public async Task<bool> SetArchivedAsync(Guid noteId, Guid userId, bool isArchived,
            CancellationToken cancellationToken = default)
        {
            var note = await _notesRepository.GetByIdAsync(
                noteId, userId, cancellationToken);

            if (note is null)
                return false;

            // Trashed notes must be restored before archiving.
            if (note.Configuration.IsTrashed)
                return false;

            note.Configuration.IsArchived = isArchived;

            return await _notesRepository.UpdateAsync(
                note, cancellationToken);
        }

        public async Task<bool> SetTrashedAsync(Guid noteId, Guid userId, bool isTrashed,
            CancellationToken cancellationToken = default)
        {
            var note = await _notesRepository.GetByIdAsync(
                noteId, userId, cancellationToken);

            if (note is null)
                return false;

            if (isTrashed)
            {
                // Move the note to trash.
                note.Configuration.IsTrashed = true;
            }
            else
            {
                // Restore the note to the active list.
                note.Configuration.IsTrashed = false;
                note.Configuration.IsArchived = false;
            }

            return await _notesRepository.UpdateAsync(
                note, cancellationToken);
        }

        public async Task<bool> DeleteAsync(Guid noteId, Guid userId,
            CancellationToken cancellationToken = default)
        {
            var note = await _notesRepository.GetByIdAsync(
                noteId, userId, cancellationToken);

            // Missing notes and non-trashed notes cannot be deleted.
            if (note is null || !note.Configuration.IsTrashed)
                return false;

            return await _notesRepository.DeleteAsync(
                noteId, userId, cancellationToken);
        }

        private static void ValidateTitle(string? title)
        {
            if (string.IsNullOrWhiteSpace(title))
            {
                throw new ArgumentException(
                    "Note title is required.");
            }
        }
    }
}